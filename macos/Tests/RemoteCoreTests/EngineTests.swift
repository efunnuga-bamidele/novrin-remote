import Foundation
import Network
import os
@testable import RemoteCore
import Testing

/// A screen whose starting, stopping and looking can be made to hang.
final class StuckScreen: ScreenSource {
    struct S { var start = false, stop = false, held: [CheckedContinuation<Void, Never>] = [], stuck = 0, look: (@Sendable () -> Void)? }
    let inner = FakeScreen(), s = OSAllocatedUnfairLock(initialState: S())
    var mayCapture: Bool { true }
    var isLocked: Bool { s.withLock { $0.look }?(); return inner.isLocked }
    func screens() async -> [ScreenInfo] { await inner.screens() }
    func changes() -> AsyncStream<ScreenChange> { inner.changes() }
    private func hang(_ on: Bool) async { if on { await withCheckedContinuation { c in s.withLock { $0.held.append(c); $0.stuck += 1 } } } }
    func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws { await hang(s.withLock { $0.start }); try await inner.start(setup, deliver: deliver) }
    func stop() async { await hang(s.withLock { $0.stop }); await inner.stop() }
    var stuck: Int { s.withLock { $0.stuck } }
    func free() { s.withLock { s in defer { s.held = [] }; (s.start, s.stop) = (false, false); return s.held }.forEach { $0.resume() } }
}
/// Keeps a port of 127.0.0.1 for itself, or finds a free one.
final class Blocker {
    let fd = socket(AF_INET, SOCK_STREAM, 0), port: Int
    init() throws {
        var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let s = fd
        try #require(withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, n) == 0 && listen(s, 1) == 0 && getsockname(s, $0, &n) == 0 } })
        port = Int(in_port_t(bigEndian: a.sin_port))
    }
    func free() { close(fd) }
}

@Suite(.serialized) struct EngineTests {
    // 1
    @Test func nothingTypedReachesALockScreenBeforeItsNews() async throws {
        let r = try await Rig { $0.look = 60 }, d = try await r.paired(), (c, _) = try await r.session(d.token)
        c.send(RemoteInput.key("ShiftLeft", down: true).message)
        #expect(await until { r.input.got.count == 1 })
        r.screen.s.withLock { $0.locked = true }
        for i in [RemoteInput.text("secret"), .key("Enter", down: true), .button(.left, down: true, x: 0, y: 0)] { c.send(i.message) }
        #expect(try await c.nextMessage()["state"] == "locked")
        c.send(Message("bye"))
        #expect(await until { await r.host.status.viewer == nil })
        #expect(r.input.got == [.key("ShiftLeft", down: true), .key("ShiftLeft", down: false)])
        await r.host.stop()
    }
    @Test(arguments: [RemoteInput.lock, .sleep]) func lockAndSleepCloseAtOnceAndALookOpensAgain(_ action: RemoteInput) async throws {
        let r = try await Rig { $0.look = 0.05; $0.closing = 0.5; $0.typingPause = 0 }, d = try await r.paired(), (c, _) = try await r.session(d.token)
        let late = c.cancel(after: 5)
        defer { late.cancel() }
        for i in [RemoteInput.key("KeyA", down: true), action, .text("secret"), .key("Enter", down: true)] { c.send(i.message) }
        #expect(try await c.nextMessage()["state"] == "locked")
        // the computer never locked: that shows after a while
        #expect(try await c.nextMessage()["state"] == "open")
        #expect(r.input.got == [.key("KeyA", down: true), .key("KeyA", down: false), action])
        c.send(RemoteInput.text("again").message)
        #expect(await until { r.input.got.last == .text("again") })
        await r.host.stop()
    }
    // 2
    private func host(_ port: Int, _ r: Rig, _ pauses: [Double]) throws -> RemoteHost {
        var t = Timing()
        t.listenAgain = pauses
        return try RemoteHost(folder: r.folder, name: "x", parts: .init(screen: r.screen, input: r.input, clipboard: r.notes, indicator: r.notes, magic: r.notes, known: { [] }), port: port, timing: t, onlyThisMac: true) { _ in true }
    }
    @Test func aTakenPortIsTriedAgain() async throws {
        let r = try await Rig(), b = try Blocker(), h = try host(b.port, r, [0.05, 0.1])
        await r.host.stop()
        await h.resume()
        #expect(await until { await h.status.problem == .portTaken })
        b.free()
        #expect(await until { await h.status.port == b.port })
        #expect(await h.status.problem == nil)
        await h.stop()
    }
    @Test func againTriesAtOnceButOnlyWhenWanted() async throws {
        let r = try await Rig(), b = try Blocker(), h = try host(b.port, r, [600])
        await r.host.stop()
        await h.again()
        #expect(await h.status.problem == nil)
        await h.resume()
        #expect(await until { await h.status.problem == .portTaken })
        b.free()
        await h.again()
        #expect(await until { await h.status.port == b.port })
        try await h.turnOff()
        await h.again()
        let s = await h.status
        #expect(!s.isOn && s.port == nil && s.problem == nil)
    }
    @Test func onlyATakenPortIsCalledSo() {
        #expect(RemoteHost.why(NWError.posix(.EADDRINUSE)) == .portTaken && RemoteHost.why(NWError.posix(.ENETDOWN)) == .cannotListen)
    }
    // 3
    @Test func oneAddressGetsThreePlacesAndFourASecond() async throws {
        let r = try await Rig(from: { $0 == 4 ? "10.0.0.2" : "10.0.0.1" })
        var all: [Channel] = []
        for _ in 0..<3 { all.append(try await r.dial()) }
        await #expect(throws: (any Error).self) { _ = try await r.dial() }
        all.append(try await r.dial())
        #expect(await r.host.waiting.count == 4)
        all.forEach { $0.cancel() }
        #expect(await until { await r.host.waiting.count == 0 })
        await r.host.stop()
        let q = try await Rig(from: { _ in "10.0.0.1" })
        for _ in 0..<4 { try await q.dial().cancel(); #expect(await until { await q.host.waiting.count == 0 }) }
        await #expect(throws: (any Error).self) { _ = try await q.dial() }
        await q.host.stop()
    }
    @Test func strangersTakeNoPlaceOfTheOthers() async throws {
        let r = try await Rig(from: { $0 < 8 ? "8.8.8.\($0)" : "10.0.0.1" })
        // they never begin with TLS
        let all = (0..<8).map { _ in NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(r.address.port))!, using: .tcp) }
        for (i, c) in all.enumerated() {
            c.start(queue: .global())
            #expect(await until { await r.host.strangers.count == min(i + 1, 4) })
            #expect(await until { if case .ready = c.state { true } else if case .failed = c.state { true } else if case .waiting = c.state { true } else { false } })
        }
        #expect(await r.host.waiting.count == 0)
        #expect(try await r.ask(Message("hello", ["token": "x"]))["code"] == "unauthorized")
        all.forEach { $0.cancel() }
        await r.host.stop()
    }
    // 4
    @Test func wakingOftenLeavesTheOthersInTheList() async throws {
        let r = try await Rig(from: { "10.0.0.\($0 % 200 + 1)" }), d = try await r.paired(), e = try await r.paired("Other")
        for (t, wake) in [(d.token, false), (e.token, true)] + Array(repeating: (d.token, true), count: 5) {
            let (c, w) = try await r.session(t, wake ? ["for": "wake"] : [:])
            #expect(w.t == "welcome")
            c.send(Message("bye"))
            #expect(await until { await r.host.status.past.allSatisfy { $0.ended != nil } })
        }
        #expect(await r.host.status.past.map { "\($0.name) \($0.onlyWake)" } == ["Phone true", "Other true", "Phone false"])
        await r.host.stop()
    }
    // 5
    @Test func theEnterOfADroppedTextIsDroppedToo() async throws {
        let r = try await Rig { $0.typingPause = 0.4 }, d = try await r.paired(), (c, _) = try await r.session(d.token)
        func type(_ i: RemoteInput) { c.send(i.message) }
        /// Moves are taken: when it arrived, everything before it was judged.
        func judged(_ x: Double) async -> Bool { type(.move(x: x, y: 0)); return await until { r.input.got.last == .move(x: x, y: 0) } }
        type(.key("ShiftLeft", down: true))
        #expect(await until { r.input.got.count == 1 })
        r.input.local.withLock { $0 = 0.5 }
        type(.text("rm"))
        type(.key("ShiftLeft", down: false))
        #expect(await until { r.input.got.count == 2 })
        r.input.local.withLock { $0 = 100 }
        type(.key("Enter", down: true))
        #expect(await judged(0.1))
        #expect(!r.input.got.contains(.key("Enter", down: true)) && r.input.got.contains(.key("ShiftLeft", down: false)))
        try await Task.sleep(for: .seconds(0.5))
        type(.text("ok"))
        type(.key("Enter", down: true))
        #expect(await until { r.input.got.suffix(2) == [.text("ok"), .key("Enter", down: true)] })
        // one that is too long is dropped as well
        type(.text(String(repeating: "a", count: 1001)))
        type(.key("Tab", down: true))
        #expect(await judged(0.2))
        #expect(!r.input.got.contains(.key("Tab", down: true)))
        await r.host.stop()
    }
    // 6
    @Test(arguments: [true, false]) func turningOffHoldsWhenThePicturesHang(_ atStart: Bool) async throws {
        let screen = StuckScreen(), r = try await Rig({ $0.capture = 0.3 }, screen: screen), d = try await r.paired(), (c, _) = try await r.session(d.token)
        screen.s.withLock { ($0.start, $0.stop) = (atStart, true) }
        c.send(Message("view", ["screen": "1"]))
        if atStart { #expect(await until { screen.stuck > 0 }) } else { _ = try await c.picture() }
        let off = Task { try await r.host.turnOff() }, done = OSAllocatedUnfairLock(initialState: false)
        Task { _ = await off.result; done.withLock { $0 = true } }
        #expect(await until { done.withLock { $0 } })
        #expect(await until { await r.host.status.viewer == nil && r.notes.shown.withLock { $0 } == ["Phone", "-"] })
        #expect(try String(contentsOf: r.folder.file("host.json"), encoding: .utf8).filter { !$0.isWhitespace }.contains(#""on":false"#))
        screen.free()
        try await off.value
    }
    @Test func offIsWrittenDownBeforeAnythingIsWaitedFor() async throws {
        let screen = StuckScreen(), r = try await Rig({ $0.capture = 60 }, screen: screen), d = try await r.paired(), (c, _) = try await r.session(d.token)
        screen.s.withLock { $0.start = true }
        c.send(Message("view", ["screen": "1"]))
        #expect(await until { screen.stuck > 0 })
        let off = Task { try await r.host.turnOff() }
        #expect(await until { (try? String(contentsOf: r.folder.file("host.json"), encoding: .utf8))?.filter { !$0.isWhitespace }.contains(#""on":false"#) == true })
        #expect(await r.host.status.viewer != nil)
        screen.free()
        try await off.value
    }
    // 7
    @Test(arguments: [true, false]) func whatTheOwnerDecidesDuringTheStartHolds(_ removes: Bool) async throws {
        let screen = StuckScreen(), r = try await Rig(screen: screen), d = try await r.paired(), looks = OSAllocatedUnfairLock(initialState: 0), host = r.host
        // the second look is the one of `start`
        screen.s.withLock { $0.look = {
            guard looks.withLock({ $0 += 1; return $0 }) == 2 else { return }
            let decided = DispatchSemaphore(value: 0)
            Task { if removes { try? await host.remove(d.id) } else { try? await host.set([.see], for: d.id) }; decided.signal() }
            #expect(decided.wait(timeout: .now() + 5) == .success)
        } }
        let (c, a) = try await r.session(d.token)
        if removes { #expect(a["code"] == "unauthorized") } else { #expect(a["rights"] == ["see"]) }
        c.cancel()
        await r.host.stop()
    }
    // 8
    @Test func mouseAndKeysDoNotWaitForThePictures() async throws {
        let screen = StuckScreen(), r = try await Rig({ $0.capture = 60 }, screen: screen), d = try await r.paired(), (c, _) = try await r.session(d.token)
        c.send(Message("view", ["screen": "1"]))
        let (h, _) = try await c.picture()
        screen.s.withLock { $0.start = true }
        let smaller = ScreenChange.screens([ScreenInfo(id: "1", name: "Main", width: 800, height: 600, main: true)])
        screen.inner.s.withLock { $0.listeners }.forEach { $0.yield(smaller) }
        #expect(await until { screen.stuck == 1 })
        c.send(Message("seen", ["number": .int(Int(h.number))]))
        c.send(RemoteInput.move(x: 0.1, y: 0).message)
        #expect(await until(2) { r.input.got == [.move(x: 0.1, y: 0)] })
        c.send(Message("view", ["screen": "1", "fps": 5]))
        c.send(RemoteInput.move(x: 0.2, y: 0).message)
        #expect(await until(2) { r.input.got.last == .move(x: 0.2, y: 0) })
        screen.free()
        await r.host.stop()
    }
}
