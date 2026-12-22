import AppKit
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// Carries bytes between a viewer and the host until the line is cut, without any goodbye.
final class Relay: Sendable {
    let port: Int
    private let cutNow = OSAllocatedUnfairLock(initialState: false)
    init(to host: Int, port wanted: Int = 0) throws {
        @Sendable func here(_ p: Int) -> sockaddr_in { var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(p).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1"); return a }
        @Sendable func with(_ a: inout sockaddr_in, _ f: (UnsafeMutablePointer<sockaddr>) -> Int32) -> Int32 { withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, f) } }
        let l = socket(AF_INET, SOCK_STREAM, 0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var a = here(wanted), n = size, on: Int32 = 1
        setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        try #require(with(&a) { bind(l, $0, size) } == 0 && listen(l, 1) == 0 && with(&a) { getsockname(l, $0, &n) } == 0)
        port = Int(in_port_t(bigEndian: a.sin_port))
        Thread.detachNewThread { [cutNow] in
            let c = accept(l, nil, nil), h = socket(AF_INET, SOCK_STREAM, 0)
            var to = here(host), buffer = [UInt8](repeating: 0, count: 65536)
            _ = with(&to) { connect(h, $0, size) }
            var p = [pollfd(fd: c, events: Int16(POLLIN), revents: 0), pollfd(fd: h, events: Int16(POLLIN), revents: 0)]
            loop: while !cutNow.withLock({ $0 }) {
                guard poll(&p, 2, 10) > 0 else { continue }
                for i in 0...1 where p[i].revents != 0 { let n = read(p[i].fd, &buffer, buffer.count); if n <= 0 || write(p[1 - i].fd, buffer, n) != n { break loop } }
            }
            var hard = linger(l_onoff: 1, l_linger: 0)
            for s in [c, h] { setsockopt(s, SOL_SOCKET, SO_LINGER, &hard, socklen_t(MemoryLayout<linger>.size)); close(s) }
            close(l)
        }
    }
    func cut() { cutNow.withLock { $0 = true } }
}

/// The first start takes a while, as on a real Mac.
final class SlowScreen: ScreenSource {
    let inner = FakeScreen(), wait = OSAllocatedUnfairLock(initialState: 200)
    var mayCapture: Bool { true }
    var isLocked: Bool { false }
    func screens() async -> [ScreenInfo] { await inner.screens() }
    func changes() -> AsyncStream<ScreenChange> { inner.changes() }
    func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws { try? await Task.sleep(for: .milliseconds(wait.withLock { w in defer { w = 0 }; return w })); try await inner.start(setup, deliver: deliver) }
    func stop() async { await inner.stop() }
}

@Suite(.serialized) struct SessionTests {
    @Test func anOldSessionsLateStopDoesNotEndTheNewOne() async throws {
        let source = SlowScreen(), old = Streamer(source) { _ in }, new = Streamer(source) { _ in }
        let wish = Streamer.Wish(screen: await source.screens()[0], index: 0, side: 800, quality: 60, fps: 15)
        let starting = Task { await old.show(wish) }
        try await Task.sleep(for: .milliseconds(50))
        _ = await old.show(nil)
        #expect(source.inner.setup == nil)
        #expect(await new.show(wish))
        _ = await starting.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(source.inner.setup != nil)
    }
    @Test func theViewerHearsWhetherControlIsAllowed() async throws {
        let r = try await Rig { $0.look = 0.05 }, d = try await r.paired()
        r.input.may.withLock { $0 = false }
        let (c, w) = try await r.session(d.token)
        let late = c.cancel(after: 10)
        defer { late.cancel() }
        #expect(w["input"] == false && w["state"] == "open")
        r.input.may.withLock { $0 = true }
        let a = try await c.nextMessage()
        #expect(a.t == "state" && a["input"] == nil && a["state"] == "open")
        r.input.may.withLock { $0 = false }
        #expect(try await c.nextMessage()["input"] == false)
        // without the right to control it is not said
        try await r.host.set([.see], for: d.id)
        #expect(try await c.nextMessage().t == "rights")
        #expect(try await c.nextMessage() == Message("state", ["state": "open"]))
        await r.host.stop()
    }
    @Test func aDroppedSocketReleasesKeysAtOnce() async throws {
        let r = try await Rig(), d = try await r.paired(), relay = try Relay(to: r.address.port)
        let c = try await Channel.dial(Address(host: "127.0.0.1", port: relay.port)!, pin: r.fingerprint, timeout: 5).channel
        c.send(Message("hello", ["token": .text(d.token)]))
        #expect(try await c.nextMessage().t == "welcome")
        c.send(RemoteInput.key("ShiftLeft", down: true).message)
        #expect(await until { r.input.got.count == 1 })
        relay.cut()
        // long before the 15 seconds after which a silent line counts as dead
        #expect(await until(3) { r.input.got.last == .key("ShiftLeft", down: false) })
        #expect(await until(3) { await r.host.status.viewer == nil })
        await r.host.stop()
    }
    @Test func atMostEightWait() async throws {
        let r = try await Rig(from: { "10.0.0.\($0 % 3 + 1)" })
        var all: [Channel] = []
        for _ in 0..<2 { for _ in 0..<4 { all.append(try await r.dial()) }; try await Task.sleep(for: .seconds(1.1)) }
        await #expect(throws: (any Error).self) { _ = try await r.dial() }
        all[0].cancel()
        try await Task.sleep(for: .milliseconds(200))
        all.append(try await r.dial())
        all.forEach { $0.cancel() }
        await r.host.stop()
    }
    @Test func theListKeepsTheLast200() async throws {
        let r = try await Rig(), d = try await r.paired()
        await r.host.stop()
        let file = r.folder.file("host.json")
        var kept = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        kept["past"] = (0..<200).map { ["id": UUID().uuidString, "name": "Old \($0)", "kind": "mac", "onlyWake": false, "began": "2026-01-01T00:00:00Z"] as [String: Any] }
        try JSONSerialization.data(withJSONObject: kept).write(to: file)
        let host = try RemoteHost(folder: r.folder, name: "x", parts: .init(screen: r.screen, input: r.input, clipboard: r.notes, indicator: r.notes, magic: r.notes, known: { [] }), port: 0, timing: Timing(), onlyThisMac: true) { _ in true }
        await host.resume()
        #expect(await until { await host.status.port != nil })
        let c = try await Channel.dial(Address(host: "127.0.0.1", port: try #require(await host.status.port))!, pin: r.fingerprint, timeout: 5).channel
        c.send(Message("hello", ["token": .text(d.token), "for": "wake"]))
        #expect(try await c.nextMessage().t == "welcome")
        let past = await host.status.past
        #expect(past.count == 200 && past[0].name == "Phone" && past[1].name == "Old 0" && past[199].name == "Old 198")
        c.cancel()
        await host.stop()
    }
    @Test func theClipboardComesOnlyWithTheRight() async throws {
        let r = try await Rig(), d = try await r.paired()
        r.notes.put("secret")
        let (c, _) = try await r.session(d.token)
        c.send(Message("get_clipboard"))
        c.send(RemoteInput.key("KeyA", down: true).message)
        #expect(await until { r.input.got.count == 1 })
        try await r.host.set([.see, .clipboard], for: d.id)
        // the first thing that comes is the change of rights, not an answer
        #expect(try await c.nextMessage().t == "rights")
        c.send(Message("get_clipboard"))
        let a = try await c.nextMessage()
        #expect(a.t == "clipboard" && a["text"] == "secret")
        r.notes.put(String(repeating: "a", count: 1024 * 1024))
        c.send(Message("get_clipboard"))
        #expect(try await c.nextMessage()["code"]?.text == "internal")
        await r.host.stop()
    }
    @Test func theClipboardOfAMac() {
        let name = NSPasteboard.Name("org.novrin.remote.test-\(UUID())"), c = MacClipboard(name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        #expect(c.get() == nil)
        c.put("héllo 👋")
        #expect(c.get() == "héllo 👋")
    }
    @Test func picturesComeBackAndTheOwnersStopEndsIt() async throws {
        let r = try await Rig(), d = try await r.paired(), (c, _) = try await r.session(d.token)
        func tell(_ x: ScreenChange) { r.screen.s.withLock { $0.listeners }.forEach { $0.yield(x) } }
        c.send(Message("view", ["screen": "1"]))
        #expect(try await c.picture().0.whole)
        tell(.screens([]))
        #expect(await until { r.screen.setup == nil })
        tell(.screens(await r.screen.screens()))
        #expect(await until { r.screen.setup != nil })
        r.screen.s.withLock { $0.setup = nil }
        tell(.stopped(byOwner: false))
        #expect(await until { r.screen.setup != nil })
        // again so soon: it does not try for ever, and says so
        r.screen.s.withLock { $0.setup = nil }
        tell(.stopped(byOwner: false))
        var last: Message?
        while last?.t != "error" { last = try await c.nextMessage() }
        #expect(last?["code"]?.text == "internal" && r.screen.setup == nil)
        tell(.stopped(byOwner: true))
        while let m = try? await c.nextMessage() { last = m }
        #expect(last?.t == "bye" && last?["why"]?.text == "disconnected")
        #expect(await until { await r.host.status.viewer == nil })
        await r.host.stop()
    }
}
