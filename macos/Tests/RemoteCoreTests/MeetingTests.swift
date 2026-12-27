import Foundation
import Network
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// Stands for a meeting point, without looking at rooms. Whoever speaks first is a host and waits; everybody else is a
/// viewer. It is joined with `to` at once or, with `joins`, with a host that waits here, as by the real one.
/// Otherwise nobody is there; with `closing` each call ends at once with that code; `mute`: it never answers a ping.
final class FakeRelay: Sendable {
    typealias Heard = (Data, isText: Bool)
    /// From now on nobody is let in.
    private let shut = OSAllocatedUnfairLock(initialState: false)
    let calls = OSAllocatedUnfairLock(initialState: 0), times = OSAllocatedUnfairLock<[ContinuousClock.Instant]>(initialState: []), relay: String
    private let listener: NWListener, open = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
    init(to: Address?, closing: UInt16? = nil, mute: Bool = false, joins: Bool = false) async throws {
        let p = NWParameters.tcp
        p.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        listener = l
        /// `asked`: what to do with the answer of a host that was called; the next one to come is it.
        let rooms = OSAllocatedUnfairLock<(hosts: [NWConnection], asked: [@Sendable (NWConnection) -> Void])>(initialState: ([], []))
        l.newConnectionHandler = { [calls, times, open, shut] c in
            calls.withLock { $0 += 1 }
            times.withLock { $0.append(.now) }
            open.withLock { $0.append(c) }
            c.start(queue: .global())
            if let closing = closing ?? (shut.withLock { $0 } ? 4001 : nil) { Task { _ = await c.say(Data(), .close, closing) }; return }
            guard to != nil || joins else { return }
            if let answered = rooms.withLock({ $0.asked.isEmpty ? nil : $0.asked.removeFirst() }) { return answered(c) }
            let spoke = OSAllocatedUnfairLock(initialState: false)
            let first = Task { let h = await c.hear(); spoke.withLock { $0 = true }; return h }
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                if spoke.withLock({ $0 }) {
                    rooms.withLock { $0.hosts.append(c) }
                    var next = await first.value
                    while let (d, isText) = next, isText {
                        let isPing = d == Data("ping".utf8)
                        if !(isPing && mute) { _ = await c.say(Data((isPing ? "pong" : #"{"t":"waiting"}"#).utf8), .text) }
                        next = await c.hear()
                    }
                    rooms.withLock { $0.hosts.removeAll { $0 === c } }
                    return c.cancel()
                }
                let isOpen = Data(#"{"t":"open"}"#.utf8)
                if let to {
                    let t = NWConnection.here(to.port)
                    t.start(queue: .global())
                    _ = await c.say(isOpen, .text)
                    Task { while let d = await t.piece(), await c.say(d, .binary) {}; c.cancel() }
                    var next = await first.value
                    while let (d, _) = next, await t.put(d) { next = await c.hear() }
                    return t.cancel()
                }
                guard let host = rooms.withLock({ $0.hosts.first }) else { _ = await c.say(Data(), .close, 4001); return }
                rooms.withLock {
                    $0.asked.append { h in
                        @Sendable func pass(_ a: NWConnection, _ early: Heard?, _ b: NWConnection) async {
                            var next = early
                            while let (d, isText) = next, !isText, await b.say(d, .binary) { next = await a.hear() }
                            _ = await b.say(Data(), .close, 4000)
                        }
                        Task { _ = await h.say(isOpen, .text); _ = await c.say(isOpen, .text); await pass(h, await h.hear(), c) }
                        Task { await pass(c, await first.value, h) }
                    }
                }
                _ = await host.say(Data(#"{"t":"call","line":"\#(String(repeating: "0a", count: 16))"}"#.utf8), .text)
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
private extension NWConnection {
    func say(_ d: Data, _ o: NWProtocolWebSocket.Opcode, _ code: UInt16? = nil) async -> Bool {
        let m = NWProtocolWebSocket.Metadata(opcode: o)
        if let code { m.closeCode = .privateCode(code) }
        return await withCheckedContinuation { k in send(content: d, contentContext: .init(identifier: "m", metadata: [m]), completion: .contentProcessed { k.resume(returning: $0 == nil) }) }
    }
    func hear() async -> FakeRelay.Heard? {
        await withCheckedContinuation { k in
            receiveMessage { d, x, _, _ in
                let o = (x?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode
                k.resume(returning: o == .text || o == .binary ? (d ?? Data(), o == .text) : nil)
            }
        }
    }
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
        // a host has two rooms and up to eight lines at the same meeting point
        let r = try await Rig(), relay = try await FakeRelay(to: r.address), many = (0..<12).map { _ in Socket(relay.relay, "call/x") }
        #expect(await until(5) { relay.calls.withLock { $0 } == 12 }, "\(relay.calls.withLock { $0 })")
        many.forEach { $0.close() }
        await r.host.stop()
    }
    @Test func theHostComesBackLaterAndLater() async throws {
        let refusing = try await FakeRelay(to: nil, closing: 4002), r = try await Rig { $0.meetAgain = [0.2, 0.6, 1.5, 30] }
        await r.host.use(MeetingPoint(typed: refusing.relay))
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
