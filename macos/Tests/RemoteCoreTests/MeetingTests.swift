import CryptoKit
import Foundation
import Network
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// One WebSocket as a server sees it, by hand: so its path is known, and several messages can go in one packet.
final class Wire: Sendable {
    typealias Heard = (Data, isText: Bool)
    private let c: NWConnection, rest = OSAllocatedUnfairLock(initialState: Data())
    init(_ c: NWConnection) { self.c = c }
    static func frame(_ d: Data, _ op: UInt8) -> Data {
        let n = d.count
        return Data([0x80 | op] + (n < 126 ? [UInt8(n)] : n < 65_536 ? [126, UInt8(n >> 8), UInt8(n & 255)] : [127] + (0..<8).map { UInt8(n >> (56 - 8 * $0) & 255) })) + d
    }
    static func text(_ s: String) -> Data { frame(Data(s.utf8), 1) }
    /// Its path. `more` goes out together with the answer.
    func shake(_ more: Data = Data()) async -> String? {
        var head = Data()
        while !head.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) { guard let b = await take(1) else { return nil }; head += b }
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        guard let key = lines.first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") })?.split(separator: " ").last else { return nil }
        let proof = Data(Insecure.SHA1.hash(data: Data("\(key)258EAFA5-E914-47DA-95CA-C5AB0DC85B11".utf8))).base64EncodedString()
        _ = await c.put(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(proof)\r\n\r\n".utf8) + more)
        return lines[0].split(separator: " ").dropFirst().first.map(String.init)
    }
    private func take(_ n: Int) async -> Data? {
        while rest.withLock({ $0.count }) < n { guard let d = await c.piece() else { return nil }; rest.withLock { $0 += d } }
        return rest.withLock { r in defer { r = Data(r.dropFirst(n)) }; return Data(r.prefix(n)) }
    }
    /// Nil at the end.
    func hear() async -> Heard? {
        while true {
            guard let h = await take(2) else { return nil }
            var n = Int(h[1] & 127)
            if n > 125 { guard let l = await take(n == 126 ? 2 : 8) else { return nil }; n = l.reduce(0) { $0 << 8 | Int($1) } }
            guard let mask = await take(4), let d = await take(n) else { return nil }
            switch h[0] & 15 {
            case 1, 2: return (Data(zip(d, 0...).map { $0 ^ mask[$1 & 3] }), h[0] & 15 == 1)
            case 8: return nil
            default: continue
            }
        }
    }
    func put(_ d: Data) async -> Bool { await c.put(d) }
    func say(_ s: String) async { _ = await put(Self.text(s)) }
    func close(_ code: UInt16) async { _ = await put(Self.frame(Data([UInt8(code >> 8), UInt8(code & 255)]), 8)); try? await Task.sleep(for: .milliseconds(50)); c.cancel() }
}

/// Stands for a meeting point. With `joins` it joins callers with the host that waits in their room, as the real one does;
/// with `to` it joins every caller with that address at once. Otherwise it stays silent; with `closing` each call ends at
/// once with that code; `mute`: it never answers a ping.
final class FakeRelay: Sendable {
    /// From now on nobody is let in.
    private let shut = OSAllocatedUnfairLock(initialState: false)
    let calls = OSAllocatedUnfairLock(initialState: 0), times = OSAllocatedUnfairLock<[ContinuousClock.Instant]>(initialState: []), relay: String
    /// How many messages went from hosts and from viewers, and how often two were joined.
    let passed = OSAllocatedUnfairLock(initialState: (hosts: 0, viewers: 0, joined: 0))
    private let rooms = OSAllocatedUnfairLock<(hosts: [String: Wire], asked: [String: @Sendable (Wire) -> Void])>(initialState: ([:], [:]))
    /// Where somebody waits.
    var waited: Set<String> { rooms.withLock { Set($0.hosts.keys) } }
    private let listener: NWListener, open = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
    init(to: Address?, closing: UInt16? = nil, mute: Bool = false, joins: Bool = false) async throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p), opened = #"{"t":"open"}"#
        listener = l
        l.newConnectionHandler = { [calls, times, open, shut, rooms, passed] c in
            calls.withLock { $0 += 1 }
            times.withLock { $0.append(.now) }
            open.withLock { $0.append(c) }
            c.start(queue: .global())
            Task {
                let w = Wire(c)
                guard let path = await w.shake()?.split(separator: "/").map(String.init), path.count > 2 else { return c.cancel() }
                if let closing = closing ?? (shut.withLock { $0 } ? 4001 : nil) { return await w.close(closing) }
                guard to != nil || joins else { return }
                let room = path[2]
                switch path[1] {
                case "wait":
                    guard let (d, _) = await w.hear(), let secret = try? Message(json: d)["secret"]?.text, sha256(Data(secret.utf8)) == room else { return await w.close(4002) }
                    rooms.withLock { $0.hosts[room] = w }
                    await w.say(#"{"t":"waiting"}"#)
                    while let (d, isText) = await w.hear(), isText { if d == Data("ping".utf8), !mute { await w.say("pong") } }
                    rooms.withLock { if $0.hosts[room] === w { $0.hosts[room] = nil } }
                    c.cancel()
                case "answer":
                    guard let join = rooms.withLock({ $0.asked.removeValue(forKey: path.last!) }) else { return await w.close(4001) }
                    join(w)
                default:
                    if let to {
                        let t = NWConnection.here(to.port)
                        t.start(queue: .global())
                        passed.withLock { $0.joined += 1 }
                        await w.say(opened)
                        Task { while let d = await t.piece(), await w.put(Wire.frame(d, 2)) {}; c.cancel() }
                        while let (d, _) = await w.hear(), await t.put(d) {}
                        return t.cancel()
                    }
                    guard let host = rooms.withLock({ $0.hosts[room] }) else { return await w.close(4001) }
                    let line = UUID().uuidString.lowercased().replacing("-", with: "")
                    @Sendable func pass(_ a: Wire, _ b: Wire, _ count: @Sendable () -> Void) async {
                        while let (d, isText) = await a.hear(), !isText { count(); guard await b.put(Wire.frame(d, 2)) else { break } }
                        await b.say(#"{"t":"ended"}"#)
                        await b.close(4000)
                    }
                    rooms.withLock {
                        $0.asked[line] = { h in
                            Task {
                                passed.withLock { $0.joined += 1 }
                                await h.say(opened)
                                await w.say(opened)
                                async let one: Void = pass(h, w) { passed.withLock { $0.hosts += 1 } }
                                await pass(w, h) { passed.withLock { $0.viewers += 1 } }
                                await one
                            }
                        }
                    }
                    await host.say(#"{"t":"call","line":"\#(line)"}"#)
                }
            }
        }
        l.start(queue: .global())
        _ = await until { l.port.map { $0.rawValue != 0 } ?? false }
        relay = "ws://127.0.0.1:\(try #require(l.port).rawValue)"
    }
    deinit { cut() }
    /// It goes away, with everything that goes through it.
    func refuse() { shut.withLock { $0 = true }; open.withLock { $0 }.forEach { $0.forceCancel() } }
    func cut() { listener.cancel(); open.withLock { $0 }.forEach { $0.forceCancel() } }
    var room: Anywhere { Anywhere(relay: relay, room: String(repeating: "a", count: 64))! }
}
/// A port of this Mac where a test does what it wants with each connection.
final class Port: Sendable {
    private let listener: NWListener
    let port: Int
    init(_ came: @escaping @Sendable (NWConnection) async -> Void) async throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { c in c.start(queue: .global()); Task { await came(c) } }
        l.start(queue: .global())
        _ = await until { l.port.map { $0.rawValue != 0 } ?? false }
        (listener, port) = (l, Int(try #require(l.port).rawValue))
    }
    deinit { listener.cancel() }
}
private extension NWConnection {
    /// Everything until the end, or until there is this much.
    func all(_ most: Int = .max) async -> Data { var got = Data(); while got.count < most, let d = await piece() { got += d }; return got }
}

@Suite(.serialized) @MainActor struct MeetingTests {
    nonisolated static let real = ProcessInfo.processInfo.environment["NOVRIN_RELAY"]
    func mine(_ relay: String? = nil, _ change: (inout Timing) -> Void = { _ in }) throws -> Computers {
        var t = Timing()
        change(&t)
        let c = Computers(folder: AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), tokens: MemoryTokens(), name: "Away Mac", timing: t)
        if let relay { try c.setMeeting(relay) }
        return c
    }

    @Test func addressesAreStrict() {
        #expect(MeetingPoint(typed: " Meet.Example.org/ ")?.relay == "wss://meet.example.org")
        let k = MeetingPoint(typed: "wss://meet.example.org:444#sesame")
        #expect(k?.relay == "wss://meet.example.org:444" && k?.key == "sesame" && MeetingPoint.sound("ws://127.0.0.1:9") != nil)
        for bad in ["", "ws://meet.example.org", "ws://127.0.0.1.example.org", "https://a.org", "wss://me@a.org", "wss://me:x@a.org", "wss://a.org?x", "wss://a.org#k", "wss://a.org/ b", "wss://" + String(repeating: "a", count: 200)] { #expect(MeetingPoint.sound(bad) == nil, "\(bad)") }
        #expect(Anywhere(relay: "wss://a.org", room: String(repeating: "A", count: 64)) == nil)
    }
    @Test func roomsAndCodesComeOutExactly() throws {
        let s = Secret(code: "ABCDEFGHJKMNPQRS")
        #expect(s.secret == "beu5hQ9gtUOga_GK4oVbOg4SJdyRut2nktEdamymSbI" && s.room == "f157a6272faad42d1c3a7eb27045455f759662f71898c69ebb9c3ce2aaf0612c")
        // the host's own secret is any 43 characters; here those from above
        let d = Secret(of: s, device: "device-1")
        #expect(d.secret == "iWq3eG-di0KNbsglKUARJg0rGjvINoEXRDQuwD7TiIE" && d.room == "eebe2d6eb9c09f8cc48d4b01a9d2a3443dbe7b6543acbde8cb21ccea72d98262")
        #expect(PairingCode.normalise("abcd-efgh-jkmn-pqrs") == "ABCDEFGHJKMNPQRS" && PairingCode.shown("ABCDEFGHJKMNPQRS") == "ABCD-EFGH-JKMN-PQRS" && PairingCode.shown("ABCDEFGHJK") == "ABCDE-FGHJK")
        #expect(PairingCode.normalise("ABCDEFGHJKMNP") == nil && PairingCode.make(16).count == 16)
        #expect([0, 1, 5, 9].map { Waiter.pause($0, Timing().meetAgain, by: 1) } == [1, 2, 60, 60])
        let old = Anywhere(relay: "wss://a.org", room: String(repeating: "b", count: 64))
        #expect(Anywhere.newest(Message("welcome"), old) == old && Anywhere.newest(Message("welcome", ["anywhere": .null]), old) == nil && Anywhere.newest(Message("welcome", ["anywhere": .object(["relay": "ws://a.org", "room": "x"])]), old) == old)
    }
    @Test func oldFilesLoad() throws {
        let all = try mine(), folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())"))
        #expect(all.meeting == nil)
        try folder.write(Data(#"[{"id":"\#(UUID())","name":"x","address":{"host":"10.0.0.1","port":8687},"fingerprint":"f","system":"mac","macs":[]}]"#.utf8), to: "computers.json")
        try folder.write(Data(#"{"on":false,"devices":[],"past":[],"targets":[]}"#.utf8), to: "host.json")
        let c = Computers(folder: folder, tokens: MemoryTokens(), name: "x")
        #expect(c.trouble == nil && c.list.first?.address?.host == "10.0.0.1" && c.list.first?.anywhere == nil)
        let n = Notes(), h = try RemoteHost(folder: folder, name: "x", parts: .init(screen: FakeScreen(), input: FakeInput(), clipboard: n, indicator: n, magic: n, known: { [] }), port: 0, timing: Timing(), onlyThisMac: true) { _ in true }
        #expect(h.damaged.isEmpty)
    }
    @Test func offDialsNobodyAndSaysNull() async throws {
        let relay = try await FakeRelay(to: nil), r = try await Rig()
        await r.host.use(MeetingPoint(typed: relay.relay))
        let code = try await r.host.newCode().code, a = try await r.ask(r.pairing(code))
        #expect(code.count == 10 && a["anywhere"] == .null)
        let (c, w) = try await r.session(try #require(a["token"]?.text))
        #expect(w["anywhere"] == .null)
        try await Task.sleep(for: .milliseconds(300))
        #expect(relay.calls.withLock { $0 } == 0)
        try await r.host.set(anywhere: true)
        #expect(await until { relay.calls.withLock { $0 } == 1 }, "the counter does count")
        c.cancel()
        await r.host.stop()
    }
    @Test func homeFirstThenTheMeetingPoint() async throws {
        let r = try await Rig(), relay = try await FakeRelay(to: r.address)
        var t = Timing()
        t.homeFirst = 0.3
        try await Channel.reach(r.address, relay.room, pin: r.fingerprint, timeout: 5, timing: t).channel.cancel()
        try await Task.sleep(for: .milliseconds(500))
        #expect(relay.calls.withLock { $0 } == 0)
        // nobody there: at once; somebody who never answers: a moment later
        t.homeFirst = 3
        var began = ContinuousClock.now
        try await Channel.reach(Address(host: "127.0.0.1", port: 1), relay.room, pin: r.fingerprint, timeout: 5, timing: t).channel.cancel()
        #expect(seconds(since: began) < 2)
        let mute = try NWListener(using: .tcp, on: .any)
        mute.newConnectionHandler = { $0.start(queue: .global()) }
        mute.start(queue: .global())
        defer { mute.cancel() }
        #expect(await until { mute.port.map { $0.rawValue != 0 } ?? false })
        (t.homeFirst, began) = (0.5, .now)
        try await Channel.reach(Address(host: "127.0.0.1", port: Int(mute.port!.rawValue)), relay.room, pin: r.fingerprint, timeout: 5, timing: t).channel.cancel()
        #expect((0.4..<2.5).contains(seconds(since: began)))
        await r.host.stop()
    }
    /// The meeting point ends TLS itself and shows a certificate of its own.
    @Test func aManInTheMiddleIsRefused() async throws {
        let thief = try await Stub { m in m.t == "pair" ? Message("paired", ["token": .text(Token.make()), "host_name": "Desk", "system": "mac", "proof": .text(String(repeating: "0", count: 64))]) : Message("welcome") }
        let relay = try await FakeRelay(to: thief.address)
        await #expect(throws: Problem.otherCertificate) { _ = try await Channel.reach(nil, relay.room, pin: String(repeating: "0", count: 64), timeout: 5, timing: Timing()) }
        #expect(thief.bytes.withLock { $0 } == 0)
        let all = try mine(relay.relay)
        await #expect(throws: Problem.notProven) { _ = try await all.pair(address: "", code: "ABCDEFGHJKMNPQRS") }
        #expect(all.list.isEmpty)
        // passing the proof on to the real one does not help either: it holds the certificate that was seen
        let r = try await Rig(), code = try await r.host.newCode().code
        #expect(try await r.ask(Message("pair", ["v": 1, "name": "Mac", "kind": "mac", "proof": .text(Proof.viewer(code: code, fingerprint: thief.fingerprint, name: "Mac"))]))["code"]?.text == "wrong_code")
        await r.host.stop()
    }
    @Test func plainWordsAndNoLongWait() async throws {
        let silent = try await FakeRelay(to: nil), began = ContinuousClock.now
        await #expect(throws: Problem.noMeetingPoint) { _ = try await mine().pair(address: " ", code: "ABCDEFGHJKMNPQRS") }
        await #expect(throws: Problem.shortCode) { _ = try await mine(silent.relay).pair(address: "", code: "ABCDEFGHJK") }
        #expect(throws: Problem.badMeetingPoint) { try mine().setMeeting("http://x") }
        await #expect(throws: Problem.meetingAway) { _ = try await mine("ws://127.0.0.1:1").pair(address: "", code: "ABCDEFGHJKMNPQRS") }
        let hasty = try mine(silent.relay) { $0.meet = 1 }
        await #expect(throws: Problem.nobodyThere) { _ = try await hasty.pair(address: "", code: "ABCDEFGHJKMNPQRS") }
        #expect(seconds(since: began) < 4)
    }
    @Test func theDoorTakesOneAndNothingPilesUp() async throws {
        // the other side never reads
        let deaf = try NWListener(using: .tcp, on: .any), kept = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
        deaf.newConnectionHandler = { c in kept.withLock { $0.append(c) }; c.start(queue: .global()) }
        deaf.start(queue: .global())
        defer { deaf.cancel(); kept.withLock { $0 }.forEach { $0.cancel() } }
        #expect(await until { deaf.port.map { $0.rawValue != 0 } ?? false })
        let relay = try await FakeRelay(to: Address(host: "127.0.0.1", port: Int(deaf.port!.rawValue))), s = Socket(relay.relay, "call/x")
        try await s.opened(within: 5)
        let door = try await Door(to: s), first = NWConnection.here(door.port), sent = OSAllocatedUnfairLock(initialState: 0)
        first.start(queue: .global())
        let pump = Task { while !Task.isCancelled, await first.put(Data(count: 65_536)) { sent.withLock { $0 += 65_536 } } }
        #expect(await until { sent.withLock { $0 } > 0 })
        let second = NWConnection.here(door.port)
        second.start(queue: .global())
        try await Task.sleep(for: .seconds(1.5))
        #expect(second.state != .ready)
        let n = sent.withLock { $0 }
        try await Task.sleep(for: .seconds(1))
        #expect(sent.withLock { $0 } == n && n < 32 << 20, "\(n)")
        pump.cancel()
        [first, second].forEach { $0.cancel() }
        s.close()
    }

    @Test func endingsAreHeardAndNothingRunsOutOfCalls() async throws {
        for (code, end) in [(4001, Socket.End.nobody), (4002, .refused), (4003, .busy), (4004, .replaced), (4005, nil)] {
            let relay = try await FakeRelay(to: nil, closing: UInt16(code)), s = Socket(relay.relay, "call/x")
            await #expect(throws: (any Error).self) { try await s.opened(within: 5) }
            #expect(s.end == end && s.wasThere, "\(code)")
        }
        // nobody waits there: at once, and not only after ten seconds
        let empty = try await FakeRelay(to: nil, closing: 4001), all = try mine(empty.relay), began = ContinuousClock.now
        await #expect(throws: Problem.nobodyThere) { _ = try await all.pair(address: "", code: "ABCDEFGHJKMNPQRS") }
        #expect(seconds(since: began) < 2)
        // a host has seventeen rooms and up to eight lines at the same meeting point, and this Mac may look at others
        let r = try await Rig(), relay = try await FakeRelay(to: r.address), many = (0..<26).map { _ in Socket(relay.relay, "call/x") }
        #expect(await until(5) { relay.calls.withLock { $0 } == 26 }, "\(relay.calls.withLock { $0 })")
        many.forEach { $0.close() }
        await r.host.stop()
    }
    @Test func theHostComesBackLaterAndLater() async throws {
        let refusing = try await FakeRelay(to: nil, closing: 4002), r = try await Rig { $0.meetAgain = [0.2, 0.6, 1.5, 30] }
        await r.host.use(MeetingPoint(typed: refusing.relay))
        _ = try await r.paired()
        try await r.host.set(anywhere: true)
        #expect(await until(8) { refusing.times.withLock { $0.count } == 4 })
        #expect(await r.host.status.meeting == .trouble(.meetingRefused))
        let t = refusing.times.withLock { $0 }, gaps = zip(t.dropFirst(), t).map { ($0 - $1) / .seconds(1) }
        #expect(zip(gaps, [0.2, 0.6, 1.5]).allSatisfy { $0 >= $1 * 0.8 && $0 < $1 * 1.2 + 0.4 }, "\(gaps)")
        // off: no more calls; a place that answers: it waits there
        try await r.host.set(anywhere: false)
        #expect(await r.host.status.meeting == nil)
        let good = try await FakeRelay(to: r.address)
        await r.host.use(MeetingPoint(typed: good.relay))
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        good.cut()
        #expect(await until { await r.host.status.meeting == .trouble(.meetingAway) })
        #expect(refusing.times.withLock { $0.count } == 4)
        let kept = r.folder.url.appendingPathComponent("room.json").path
        #expect(try FileManager.default.attributesOfItem(atPath: kept)[.posixPermissions] as? Int == 0o600)
        await r.host.stop()
        #expect(await r.host.status.meeting == nil)
    }
    @Test func aSilentMeetingPointCountsAsGone() async throws {
        let r = try await Rig(), good = try await FakeRelay(to: r.address), dead = try await FakeRelay(to: r.address, mute: true)
        var t = Timing()
        (t.meetPing, t.meetDead, t.meetAgain) = (0.3, 1, [0.1])
        let waiters = [good, dead].map { Waiter(MeetingPoint(typed: $0.relay)!, Secret(code: "ABCDEFGHJKMNPQRS"), port: r.address.port, lines: Lines(), timing: t) }
        #expect(await until(5) { dead.calls.withLock { $0 } == 3 })
        #expect(good.calls.withLock { $0 } == 1 && waiters[0].state == .waiting)
        waiters.forEach { $0.stop() }
        await r.host.stop()
    }
    /// Paired by code alone; then the meeting point goes away in the middle.
    @Test func theMeetingPointGoesAwayInTheMiddle() async throws {
        let r = try await Rig(), relay = try await FakeRelay(to: r.address)
        r.screen.s.withLock { $0.real = true }
        await r.host.use(MeetingPoint(typed: relay.relay))
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        let all = try mine(relay.relay) { $0.reconnect = 2 }, code = try await r.host.newCode()
        #expect(code.code.count == 16)
        let c = try await all.pair(address: "", code: code.shown), s = ViewerSession(all, c.id, clipboard: Notes())
        #expect(c.address == nil && c.anywhere?.relay == relay.relay && c.fingerprint == r.fingerprint)
        s.connect()
        #expect(await until { s.picture != nil }, "\(s.state)")
        let began = ContinuousClock.now
        relay.cut()
        #expect(await until(2) { s.state == .again }, "\(s.state)")
        #expect(await until(5) { if case .ended(let w) = s.state { w.contains("broke and did not come back") } else { false } }, "\(s.state)")
        #expect(seconds(since: began) < 4)
        #expect(await all.look(c.id) == .meetingAway)
        await r.host.stop()
    }
    @Test func aBrokenLineCallsTheMeetingPointSeldomAndHomeOften() async throws {
        let r = try await Rig { $0.meetAgain = [60] }, relay = try await FakeRelay(to: r.address), home = try NWListener(using: .tcp, on: .any), knocks = OSAllocatedUnfairLock(initialState: 0)
        home.newConnectionHandler = { c in knocks.withLock { $0 += 1 }; c.start(queue: .global()); c.cancel() }
        home.start(queue: .global())
        r.screen.s.withLock { $0.real = true }
        await r.host.use(MeetingPoint(typed: relay.relay))
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        #expect(Timing().callAgain == 3 && Timing().again == 0.5)
        let all = try mine(relay.relay) { ($0.reconnect, $0.again, $0.callAgain) = (3.2, 0.2, 1) }
        let c = try await all.pair(address: "", code: try await r.host.newCode().shown), s = ViewerSession(all, c.id, clipboard: Notes())
        s.connect()
        #expect(await until { s.picture != nil }, "\(s.state)")
        try all.move(c.id, to: "127.0.0.1:\(try #require(home.port).rawValue)")
        // the line is older than the pause, so the first try calls at once
        try await Task.sleep(for: .seconds(1.1))
        let before = relay.times.withLock { $0.count }
        relay.refuse()
        #expect(await until(8) { if case .ended = s.state { true } else { false } }, "\(s.state)")
        let times = Array(relay.times.withLock { $0 }.dropFirst(before)), tries = knocks.withLock { $0 }
        #expect((2...4).contains(times.count), "\(times.count) calls")
        #expect(zip(times, times.dropFirst()).allSatisfy { ($1 - $0) / .seconds(1) > 0.9 })
        #expect(tries >= 8, "\(tries) tries at home")
        home.cancel()
        await r.host.stop()
    }
    @Test func theMeetingPointIsLeftAlone() async throws {
        let empty = try await FakeRelay(to: nil, closing: 4001), folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), macs = ["aa:bb:cc:dd:ee:01"]
        let c = Computer(id: UUID(), name: "Desk", address: Address(host: "127.0.0.1", port: 1), anywhere: empty.room, fingerprint: String(repeating: "0", count: 64), system: "mac", macs: macs)
        try JSONStore<[Computer]>(folder: folder, name: "computers.json").save([c])
        var t = Timing()
        t.lookAway = 1
        let all = Computers(folder: folder, tokens: MemoryTokens(), name: "Me", timing: t)
        for _ in 0..<5 { #expect(await all.look(c.id) == .notReached) }
        #expect(empty.calls.withLock { $0 } == 1 && Timing().lookAway == 60 && Timing().wakeAway == 10)
        try await Task.sleep(for: .seconds(1.1))
        #expect(await all.look(c.id) == .notReached)
        #expect(empty.calls.withLock { $0 } == 2)
        // ninety seconds of waking
        let quick = WakingTests.Quick(), w = Waking(all, c.id, sender: Notes(), clock: quick.clock)
        w.start()
        #expect(await until(20) { w.state != .going })
        #expect((8...9).contains(empty.calls.withLock { $0 } - 2), "\(empty.calls.withLock { $0 })")
        // it is there, and stays there without another call
        let r = try await Rig(), relay = try await FakeRelay(to: r.address)
        let d = Computer(id: UUID(), name: "Desk", address: nil, anywhere: relay.room, fingerprint: r.fingerprint, system: "mac", macs: macs)
        try JSONStore<[Computer]>(folder: folder, name: "computers.json").save([d])
        let there = Computers(folder: folder, tokens: MemoryTokens(), name: "Me")
        for _ in 0..<3 { #expect(await there.look(d.id) == nil) }
        #expect(relay.calls.withLock { $0 } == 1)
        await r.host.stop()
    }

    // MARK: a room for each device

    /// Through its own room, as a device that was paired before.
    private func enter(_ r: Rig, _ a: Anywhere, _ token: String, _ more: KeyValuePairs<String, Json> = [:]) async throws -> (Channel, Message) {
        let c = try await Channel.reach(nil, a, pin: r.fingerprint, timeout: 5, timing: Timing(), reader: FrameReader(pictures: true, clipboard: true)).channel
        c.send(Message("hello", ["v": 1, "token": .text(token)]).adding(more))
        return (c, try await c.nextMessage())
    }
    private func nobodyWaits(_ a: Anywhere) async -> Bool {
        let s = Socket(a.relay, "call/\(a.room)")
        defer { s.close() }
        return (try? await s.opened(within: 3)) == nil && s.end == .nobody
    }
    @Test func aRemovedDevicesRoomIsDeadAndTheOthersGoOn() async throws {
        let fake = try await FakeRelay(to: nil, joins: true), relay = Self.real ?? fake.relay, r = try await Rig({ $0.meetAgain = [0.2] }, from: { "10.0.0.\($0 + 1)" })
        await r.host.use(MeetingPoint(typed: relay))
        try await r.host.set(anywhere: true)
        #expect(await r.host.status.meeting == .waiting && fake.calls.withLock { $0 } == 0, "nothing to wait in, and still on")
        func pair(_ name: String) async throws -> (id: String, token: String, at: Anywhere) {
            let a = try await r.ask(r.pairing(try await r.host.newCode().code, name: name))
            return (try #require(a["device_id"]?.text), try #require(a["token"]?.text), try #require(Anywhere.newest(a, nil)))
        }
        let one = try await pair("One"), two = try await pair("Two")
        #expect(one.at.room != two.at.room)
        #expect(await r.host.status.meeting == .waiting, "they wait for it before it hears that it is paired")
        let (seen, w) = try await enter(r, one.at, one.token), (other, _) = try await enter(r, two.at, two.token, ["for": "wake"])
        #expect(w["anywhere"] == one.at.json)
        // it never says anything, and nobody knows whose line it is
        let quiet = try await Channel.reach(nil, one.at, pin: r.fingerprint, timeout: 5, timing: Timing()).channel
        async let gone = seen.ends(within: 3), goneToo = quiet.ends(within: 3)
        try await r.host.remove(one.id)
        #expect(await gone)
        #expect(await goneToo)
        #expect(await until { await nobodyWaits(one.at) })
        other.send(Message("remember", ["name": "Box", "mac": "aa:bb:cc:dd:ee:09"]))
        #expect(try await other.nextMessage().t == "remembered", "its line was not touched")
        other.cancel()
        let (again, x) = try await enter(r, two.at, two.token)
        #expect(x.t == "welcome" && x["anywhere"] == two.at.json)
        #expect(await r.host.status.meeting == .waiting)
        again.cancel()
        await r.host.stop()
    }
    @Test func theSixteenSeenLastAreWaitedFor() async throws {
        let relay = try await FakeRelay(to: nil, joins: true), r = try await Rig(from: { "10.0.0.\($0 + 1)" })
        await r.host.use(MeetingPoint(typed: relay.relay))
        try await r.host.set(anywhere: true)
        var all: [(token: String, room: String)] = []
        for n in 0..<17 {
            let a = try await r.ask(r.pairing(try await r.host.newCode().code, name: "D\(n)"))
            all.append((try #require(a["token"]?.text), try #require(a["anywhere"]?["room"]?.text)))
        }
        #expect(await until { relay.waited == Set(all.dropFirst().map(\.room)) }, "\(relay.waited.count)")
        #expect(await r.host.status.meeting == .waiting)
        // seen again: it takes the place of the one that was not seen for longest
        try await r.session(all[0].token).0.cancel()
        #expect(await until { relay.waited == Set(([all[0]] + all.dropFirst(2)).map(\.room)) })
        await r.host.stop()
    }
    @Test func thirtyCallsAMinuteInOneRoom() async throws {
        let relay = try await FakeRelay(to: nil, closing: 4001), lines = Lines(), now = ContinuousClock.now
        func call(_ room: String, _ times: Int, _ at: ContinuousClock.Instant) async {
            for _ in 0..<times {
                #expect(await until { lines.count == 0 })
                lines.take(relay.relay, room, "l", port: 1, timing: Timing(), now: at)
            }
            #expect(await until { lines.count == 0 })
        }
        await call("a", 40, now)
        #expect(relay.calls.withLock { $0 } == 30)
        await call("b", 2, now)
        #expect(relay.calls.withLock { $0 } == 32, "the other rooms still answer")
        await call("a", 1, now + .seconds(61))
        #expect(relay.calls.withLock { $0 } == 33)
    }

    // MARK: the bridge

    /// The port is not known yet when the wait for it is cut short.
    @Test func cancelledWhileTheOneTimePortOpens() async throws {
        let s = Socket("ws://127.0.0.1:1", "call/x")
        for n in 0..<200 {
            let t = Task { try await Door(to: s) }
            for _ in 0..<n % 8 { await Task.yield() }
            t.cancel()
            if case .success(let door) = await t.result { #expect(door.port > 0); door.close() }
        }
        // the whole way, right after `open`
        let r = try await Rig(), relay = try await FakeRelay(to: r.address), room = relay.room, pin = r.fingerprint
        for n in 0..<60 {
            let before = relay.passed.withLock { $0.joined }
            let t = Task { try await Channel.reach(nil, room, pin: pin, timeout: 5, timing: Timing()).channel.cancel() }
            while relay.passed.withLock({ $0.joined }) == before { await Task.yield() }
            try await Task.sleep(for: .microseconds(n * 20))
            t.cancel()
            _ = await t.result
        }
        await r.host.stop()
    }
    @Test func smallPiecesGoTogetherWholeAndInOrder() async throws {
        let pieces = (0..<200).map { Data("piece \($0) of many\n".utf8) }, whole = pieces.reduce(Data(), +)
        @Sendable func pour(_ c: NWConnection) async { for p in pieces { _ = await c.put(p); try? await Task.sleep(for: .microseconds(200)) } }
        // it hears everything first, answers in the same way, and hangs up at once
        let got = OSAllocatedUnfairLock(initialState: Data())
        let home = try await Port { c in let d = await c.all(whole.count); got.withLock { $0 = d }; await pour(c); c.cancel() }
        let relay = try await FakeRelay(to: nil, joins: true), code = Secret(code: "ABCDEFGHJKMNPQRS"), lines = Lines()
        let waiter = Waiter(MeetingPoint(typed: relay.relay)!, code, port: home.port, lines: lines, timing: Timing())
        #expect(await until { waiter.state == .waiting })
        let s = Socket(relay.relay, "call/\(code.room)")
        try await s.opened(within: 5)
        let door = try await Door(to: s), c = NWConnection.here(door.port)
        c.start(queue: .global())
        await pour(c)
        let back = await c.all()
        #expect(got.withLock { $0 } == whole && back == whole)
        let n = relay.passed.withLock { $0 }
        #expect((1...60).contains(n.viewers) && (1...60).contains(n.hosts), "\(n)")
        waiter.stop()
        lines.stop()
    }
    /// All of it in one packet, and nobody hangs up: only `ended` says that it is over.
    @Test func whatComesWithOpenArrivesAndEndedEndsAtOnce() async throws {
        let early = Data((0..<3000).map { UInt8($0 % 251) }), kept = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
        let relay = try await Port { c in
            kept.withLock { $0.append(c) }
            _ = await Wire(c).shake(Wire.text(#"{"t":"open"}"#) + Wire.frame(early.prefix(1000), 2) + Wire.frame(early.dropFirst(1000), 2) + Wire.text(#"{"t":"ended"}"#))
        }
        let place = "ws://127.0.0.1:\(relay.port)", s = Socket(place, "call/x")
        try await s.opened(within: 5)
        let c = NWConnection.here(try await Door(to: s).port)
        var began = ContinuousClock.now
        c.start(queue: .global())
        #expect(await c.all() == early)
        #expect(seconds(since: began) < 1)
        // and at the host
        let got = OSAllocatedUnfairLock<Data?>(initialState: nil), home = try await Port { c in let d = await c.all(); got.withLock { $0 = d } }, lines = Lines()
        began = .now
        lines.take(place, "x", "l", port: home.port, timing: Timing())
        #expect(await until(2) { got.withLock { $0 } != nil && lines.count == 0 })
        #expect(got.withLock { $0 } == early && seconds(since: began) < 1)
        kept.withLock { $0 }.forEach { $0.cancel() }
    }

    // MARK: through the real one

    @Test(.enabled(if: real != nil)) func byCodeAloneThroughTheRealOne() async throws { try await wholeWay(Self.real!, looksAtRooms: true) }
    /// Both bridges, with something in between that only joins them.
    @Test func byCodeAloneFromEndToEnd() async throws {
        let relay = try await FakeRelay(to: nil, joins: true)
        try await wholeWay(relay.relay, looksAtRooms: false)
    }
    /// On again while the goodbye is still on its way: the new lines are not cut with the old ones.
    @Test func offAndOnAgainAtOnce() async throws {
        let relay = try await FakeRelay(to: nil, joins: true), r = try await Rig()
        await r.host.use(MeetingPoint(typed: relay.relay))
        try await r.host.set(anywhere: true)
        // it never hangs up, so saying goodbye takes its full second
        let (stubborn, _) = try await r.session(try await r.paired().token), over = OSAllocatedUnfairLock(initialState: false)
        let off = Task { try await r.host.turnOff(); over.withLock { $0 = true } }
        #expect(await until { await r.host.status.port == nil })
        try await r.host.turnOn()
        #expect(!over.withLock { $0 })
        try await off.value
        stubborn.cancel()
        #expect(await until { await r.host.status.meeting == .waiting })
        let all = try mine(relay.relay) { $0.meet = 3 }, code = try await r.host.newCode()
        #expect(await until { await r.host.status.meeting == .waiting })
        #expect(try await all.pair(address: "", code: code.shown).fingerprint == r.fingerprint)
        await r.host.stop()
    }
    private func wholeWay(_ relay: String, looksAtRooms: Bool) async throws {
        let r = try await Rig { $0.meetAgain = [0.2] }
        r.screen.s.withLock { $0.real = true }
        await r.host.use(MeetingPoint(typed: relay))
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        let all = try mine(relay) { $0.reconnect = 2 }
        if looksAtRooms { await #expect(throws: Problem.nobodyThere) { _ = try await all.pair(address: "", code: "ABCDEFGHJKMNPQRS") } }
        let code = try await r.host.newCode()
        #expect(code.code.count == 16)
        var c: Computer?
        #expect(await until { c = try? await all.pair(address: "", code: code.shown); return c != nil })
        let id = try #require(c).id
        #expect(c?.address == nil && c?.anywhere != nil && c?.fingerprint == r.fingerprint)
        func open() async -> ViewerSession {
            let s = ViewerSession(all, id, clipboard: Notes())
            s.connect()
            #expect(await until { s.picture != nil }, "\(s.state)")
            return s
        }
        var s = await open()
        s.send(.text("héllo"))
        #expect(await until { r.input.got.contains(.text("héllo")) })
        await s.close()
        #expect(await until { await r.host.status.viewer == nil })
        s = await open()
        await r.host.disconnect()
        #expect(await until { if case .ended = s.state { true } else { false } })
        s = await open()
        let began = ContinuousClock.now
        try await r.host.set(anywhere: false)
        #expect(await until { await r.host.status.viewer == nil } && seconds(since: began) < 1.5)
        #expect(await until { if case .ended = s.state { true } else { false } }, "nobody waits there any more")
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        s = await open()
        try await r.host.turnOff()
        #expect(await until(2) { if case .ended(let w) = s.state { w.contains("turned off") } else { false } })
        #expect(await all.look(id) == .notReached)
        await r.host.stop()
    }
}
