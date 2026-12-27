import Foundation
import Network
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// Stands for a meeting point. Whoever speaks first is a host and waits; everybody else is a viewer, who is joined
/// with `to` at once. Without `to` nobody is there; with `closing` each call ends at once with that code; `mute`: it never answers a ping.
final class FakeRelay: Sendable {
    let calls = OSAllocatedUnfairLock(initialState: 0), times = OSAllocatedUnfairLock<[ContinuousClock.Instant]>(initialState: []), relay: String
    private let listener: NWListener, open = OSAllocatedUnfairLock<[NWConnection]>(initialState: [])
    init(to: Address?, closing: UInt16? = nil, mute: Bool = false) async throws {
        let p = NWParameters.tcp
        p.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        listener = l
        l.newConnectionHandler = { [calls, times, open] c in
            calls.withLock { $0 += 1 }
            times.withLock { $0.append(.now) }
            open.withLock { $0.append(c) }
            c.start(queue: .global())
            @Sendable func say(_ d: Data, _ o: NWProtocolWebSocket.Opcode, _ code: UInt16? = nil) async -> Bool {
                let m = NWProtocolWebSocket.Metadata(opcode: o)
                if let code { m.closeCode = .privateCode(code) }
                return await withCheckedContinuation { k in c.send(content: d, contentContext: .init(identifier: "m", metadata: [m]), completion: .contentProcessed { k.resume(returning: $0 == nil) }) }
            }
            @Sendable func hear() async -> (Data, isText: Bool)? {
                await withCheckedContinuation { k in c.receiveMessage { d, x, _, _ in k.resume(returning: d.map { ($0, (x?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata)?.opcode == .text) }) } }
            }
            if let closing { Task { _ = await say(Data(), .close, closing) }; return }
            guard let to else { return }
            let isHost = OSAllocatedUnfairLock(initialState: false), t = NWConnection.here(to.port)
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                guard !isHost.withLock({ $0 }) else { return }
                t.start(queue: .global())
                _ = await say(Data(#"{"t":"open"}"#.utf8), .text)
                while let d = await t.piece(), await say(d, .binary) {}
                c.cancel()
            }
            Task {
                while let (d, isText) = await hear() {
                    if isText {
                        isHost.withLock { $0 = true }
                        if mute, d == Data("ping".utf8) { continue }
                        _ = await say(Data((d == Data("ping".utf8) ? "pong" : #"{"t":"waiting"}"#).utf8), .text)
                    } else if !(await t.put(d)) { break }
                }
                t.cancel()
            }
        }
        l.start(queue: .global())
        _ = await until { l.port.map { $0.rawValue != 0 } ?? false }
        relay = "ws://127.0.0.1:\(try #require(l.port).rawValue)"
    }
    deinit { cut() }
    /// It goes away, with everything that goes through it.
    func cut() { listener.cancel(); open.withLock { $0 }.forEach { $0.forceCancel() } }
    var room: Anywhere { Anywhere(relay: relay, room: String(repeating: "a", count: 64))! }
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

    @Test(.enabled(if: real != nil)) func byCodeAloneThroughTheRealOne() async throws {
        let r = try await Rig { $0.meetAgain = [0.2] }
        r.screen.s.withLock { $0.real = true }
        await r.host.use(MeetingPoint(typed: Self.real!))
        try await r.host.set(anywhere: true)
        #expect(await until { await r.host.status.meeting == .waiting })
        let all = try mine(Self.real!) { $0.reconnect = 2 }
        await #expect(throws: Problem.nobodyThere) { _ = try await all.pair(address: "", code: "ABCDEFGHJKMNPQRS") }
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
