import Foundation
import ImageIO
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// With `real` it is a grey JPEG as bright as its number; 99 is a broken one.
struct FakeShot: Shot {
    let n: Int, width, height: Int
    var real = false
    func changes(since earlier: any Shot) -> [PixelRect] { (earlier as! FakeShot).n == n ? [] : [PixelRect(x: 16, y: 16, w: 32, h: 32)] }
    func jpeg(_ part: PixelRect, quality: Int) -> Data? { real && n != 99 ? greyJPEG(n, part.w, part.h) : Data("\(n)".utf8) }
}
func greyJPEG(_ n: Int, _ w: Int, _ h: Int) -> Data {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!, v = CGFloat(n) / 255
    c.setFillColor(CGColor(srgbRed: v, green: v, blue: v, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let d = NSMutableData(), to = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(to, c.makeImage()!, nil)
    CGImageDestinationFinalize(to)
    return d as Data
}
final class FakeScreen: ScreenSource {
    struct S { var locked = false, real = false, setup: CaptureSetup?, deliver: (@Sendable (any Shot) -> Void)?, listeners: [AsyncStream<ScreenChange>.Continuation] = [] }
    let s = OSAllocatedUnfairLock(initialState: S())
    var mayCapture: Bool { true }
    var isLocked: Bool { s.withLock { $0.locked } }
    var setup: CaptureSetup? { s.withLock { $0.setup } }
    func screens() async -> [ScreenInfo] { [ScreenInfo(id: "1", name: "Main", width: 1600, height: 900, main: true)] }
    func changes() -> AsyncStream<ScreenChange> { let (a, c) = AsyncStream<ScreenChange>.makeStream(); s.withLock { $0.listeners.append(c) }; return a }
    func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws { s.withLock { $0.setup = setup; $0.deliver = deliver }; show(0) }
    func stop() async { s.withLock { $0.setup = nil; $0.deliver = nil } }
    func show(_ n: Int) { let (d, c, real) = s.withLock { ($0.deliver, $0.setup, $0.real) }; if let d, let c { d(FakeShot(n: n, width: c.width, height: c.height, real: real)) } }
    func lock(_ on: Bool) { s.withLock { $0.locked = on; return $0.listeners }.forEach { $0.yield(.locked(on)) } }
}
final class FakeInput: InputSink {
    let all = OSAllocatedUnfairLock<[RemoteInput]>(initialState: []), local = OSAllocatedUnfairLock(initialState: 100.0), may = OSAllocatedUnfairLock(initialState: true)
    var mayControl: Bool { may.withLock { $0 } }
    func begin() {}
    func end() {}
    func send(_ input: RemoteInput, screen: String) { all.withLock { $0.append(input) } }
    var sinceLocalInput: Double { local.withLock { $0 } }
    var got: [RemoteInput] { all.withLock { $0 } }
}
final class Notes: ClipboardSink, Indicator, MagicSender {
    let shown = OSAllocatedUnfairLock<[String]>(initialState: []), willing = OSAllocatedUnfairLock(initialState: true), packets = OSAllocatedUnfairLock<[Data]>(initialState: []), texts = OSAllocatedUnfairLock<[String]>(initialState: [])
    func put(_ text: String) { texts.withLock { $0.append(text) } }
    func get() -> String? { texts.withLock { $0.last } }
    func show(_ viewer: ConnectedViewer) async -> Bool { shown.withLock { $0.append(viewer.name) }; return willing.withLock { $0 } }
    func hide() async { shown.withLock { $0.append("-") } }
    func send(_ packet: Data) -> Int { packets.withLock { $0.append(packet) }; return 1 }
}
func until(_ s: Double = 5, isolation: isolated (any Actor)? = #isolation, _ what: () async -> Bool) async -> Bool {
    let t = ContinuousClock.now
    while seconds(since: t) < s { if await what() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return false
}

/// A host with fakes on 127.0.0.1, on a free port.
final class Rig: Sendable {
    let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), screen = FakeScreen(), input = FakeInput(), notes = Notes()
    let host: RemoteHost, address: Address, fingerprint: String
    /// `from`: the pretended address of each caller, one after another.
    init(_ change: @Sendable (inout Timing) -> Void = { _ in }, screen other: (any ScreenSource)? = nil, from: (@Sendable (Int) -> String)? = nil, allows: @escaping @Sendable (Peer) -> Bool = { $0.isHome }) async throws {
        let callers = OSAllocatedUnfairLock(initialState: 0)
        var t = Timing()
        change(&t)
        host = try RemoteHost(folder: folder, name: "Test Mac", parts: .init(screen: other ?? screen, input: input, clipboard: notes, indicator: notes, magic: notes, known: { ["aa:bb:cc:dd:ee:01"] }), port: 0, timing: t, onlyThisMac: true, allows: allows) { e in
            from.map { f in Peer(f(callers.withLock { n in defer { n += 1 }; return n })) } ?? Peer(e)
        }
        try await host.turnOn()
        let host = host
        _ = await until { await host.status.port != nil }
        address = Address(host: "127.0.0.1", port: try #require(await host.status.port))!
        fingerprint = try HostIdentity.load(from: folder).fingerprint
    }
    deinit { try? FileManager.default.removeItem(at: folder.url) }
    func dial(_ pin: String? = nil) async throws -> Channel { try await Channel.dial(address, pin: pin ?? fingerprint, timeout: 5, reader: FrameReader(pictures: true, clipboard: true)).channel }
    func ask(_ m: Message) async throws -> Message { let c = try await dial(); c.send(m); defer { c.cancel() }; return try await c.nextMessage() }
    func pairing(_ code: String, name: String = "Phone") -> Message { Message("pair", ["v": 1, "name": .text(name), "kind": "android", "proof": .text(Proof.viewer(code: code, fingerprint: fingerprint, name: name))]) }
    /// Paired by hand in the host's own way; the four a second are used up quickly otherwise.
    func paired(_ name: String = "Phone") async throws -> (token: String, id: String) {
        let a = try await ask(pairing(try await host.newCode().code, name: name))
        return (try #require(a["token"]?.text), try #require(a["device_id"]?.text))
    }
    func session(_ token: String, _ more: KeyValuePairs<String, Json> = [:]) async throws -> (Channel, Message) {
        let c = try await dial()
        c.send(Message("hello", ["v": 1, "token": .text(token), "max_side": 2560]).adding(more))
        return (c, try await c.nextMessage())
    }
}
extension Channel {
    func picture() async throws -> (PictureHeader, String) { while true { if case .picture(let h, let j) = try await next() { return (h, String(decoding: j, as: UTF8.self)) } } }
    func ends(within s: Double = 4) async -> Bool { let end = cancel(after: s), t = ContinuousClock.now; while (try? await next()) != nil {}; end.cancel(); return seconds(since: t) < s - 0.1 }
}

@Suite(.serialized) struct HostTests {
    @Test func pairingRightWrongReusedExpired() async throws {
        let r = try await Rig { $0.codeLives = 1.5 }
        #expect(try await r.ask(r.pairing("0000000000"))["code"]?.text == "code_expired")
        let code = try await r.host.newCode().code
        #expect(try await r.ask(r.pairing(code == "0000000000" ? "1111111111" : "0000000000"))["code"]?.text == "wrong_code")
        let a = try await r.ask(r.pairing(code))
        let token = try #require(a["token"]?.text)
        #expect(a["proof"]?.text == Proof.host(code: code, fingerprint: r.fingerprint, token: token))
        #expect(try await r.ask(r.pairing(code))["code"]?.text == "code_expired")
        let saved = try String(contentsOf: r.folder.file("host.json"), encoding: .utf8)
        #expect(!saved.contains(token) && saved.contains(sha256(Data(token.utf8))))
        #expect(await r.host.status.devices.first?.rights == [.see, .control])
        let late = try await r.host.newCode().code
        try await Task.sleep(for: .seconds(1.6))
        #expect(try await r.ask(r.pairing(late))["code"]?.text == "code_expired")
        await r.host.stop()
    }
    @Test func parallelTriesCountOneByOne() async throws {
        let r = try await Rig(from: { "10.0.0.\($0 % 4 + 1)" })
        let code = try await r.host.newCode().code
        var codes: [String] = []
        for _ in 0..<2 {
            codes += try await withThrowingTaskGroup(of: String.self) { g in
                for _ in 0..<4 { g.addTask { try await r.ask(Message("pair", ["name": "x", "proof": "y"]))["code"]?.text ?? "" } }
                return try await g.reduce(into: []) { $0.append($1) }
            }
            try await Task.sleep(for: .seconds(1.1))
        }
        #expect(codes.filter { $0 == "wrong_code" }.count == 5 && codes.filter { $0 == "too_many_tries" }.count == 3)
        #expect(try await r.ask(r.pairing(code))["code"]?.text == "too_many_tries")
        await r.host.stop()
    }
    @Test func anotherCertificateGetsNothing() async throws {
        let r = try await Rig()
        await #expect(throws: Problem.otherCertificate) { _ = try await r.dial(String(repeating: "0", count: 64)) }
        #expect(try await Channel.dial(r.address, pin: nil, timeout: 5).fingerprint == r.fingerprint)
        #expect(try await r.ask(Message("hello", ["token": "nonsense"]))["code"]?.text == "unauthorized")
        await r.host.stop()
    }
    @Test func offUntilTurnedOnAndOnlyFromHome() async throws {
        let r = try await Rig(allows: { _ in false })
        #expect(try await r.ask(Message("hello", ["token": "x"]))["code"]?.text == "not_home_network")
        try await r.host.turnOff()
        // the system closes the door a moment later; nobody gets in meanwhile
        var problem: Problem?
        #expect(await until {
            do { _ = try await r.dial(); Issue.record("somebody got in while it was off"); return true } catch { problem = error as? Problem }
            return problem == .notReached
        })
        let fresh = try RemoteHost(folder: AppFolder(url: r.folder.url.appendingPathComponent("new")), name: "x", parts: .init(screen: r.screen, input: r.input, clipboard: r.notes, indicator: r.notes, magic: r.notes, known: { [] }), port: 0, timing: Timing(), onlyThisMac: true) { _ in true }
        await fresh.resume()
        try await Task.sleep(for: .milliseconds(200))
        let s = await fresh.status
        #expect(!s.isOn && s.port == nil)
    }
    @Test func limitsBeforeWelcome() async throws {
        let r = try await Rig({ $0.beforeWelcome = 1.5 }, from: { $0 == 3 ? "10.0.0.2" : "10.0.0.1" })
        let quiet = try await r.dial(), long = try await r.dial(), garbage = try await r.dial(), deep = try await r.dial()
        for _ in 0..<5 { long.send(Message("later", ["x": .text(String(repeating: "a", count: 900))])) }
        #expect(await long.ends(within: 1.2))
        garbage.send(.picture(PictureHeader(number: 1, screen: 0, whole: true, last: true, width: 1, height: 1, x: 0, y: 0, w: 1, h: 1, ms: 0), jpeg: Data([1])))
        #expect(await garbage.ends(within: 1.2))
        deep.send(Message("clipboard", ["text": .text(String(repeating: "a", count: 100_000))]))
        #expect(await deep.ends(within: 1.2))
        #expect(await quiet.ends(within: 3))
        await r.host.stop()
    }
    /// What comes from this Mac itself may be a slow line from the meeting point.
    @Test func whoComesFromFarGetsMoreTime() async throws {
        let r = try await Rig({ $0.beforeWelcome = 0.4; $0.far = 2 }, from: { $0 == 0 ? "10.0.0.1" : "127.0.0.1" })
        let home = try await r.dial(), far = try await r.dial()
        #expect(await home.ends(within: 1.2))
        #expect(await !far.ends(within: 0.2))
        #expect(await far.ends(within: 3))
        await r.host.stop()
    }
    @Test func rightsAreTheHostsAndPlacesAreClamped() async throws {
        let r = try await Rig(), d = try await r.paired()
        let (c, w) = try await r.session(d.token)
        #expect(w.t == "welcome" && w["rights"] == ["see", "control"] && w["state"]?.text == "open" && w["screens"]?.list?.first?["width"]?.int == 1600)
        #expect(r.notes.shown.withLock { $0 } == ["Phone"])
        c.send(Message("unknown", ["x": 1]))
        c.send(Message("move", ["x": -3, "y": 9]))
        #expect(await until { r.input.got == [.move(x: 0, y: 1)] })
        c.send(Message("clipboard", ["text": "secret"]))
        c.send(RemoteInput.key("KeyA", down: true).message)
        #expect(await until { r.input.got.last == .key("KeyA", down: true) })
        try await r.host.set([.see, .clipboard], for: d.id)
        #expect(await until { r.input.got.last == .key("KeyA", down: false) })
        #expect(try await c.nextMessage()["rights"] == ["see", "clipboard"])
        c.send(RemoteInput.text("x").message)
        c.send(RemoteInput.lock.message)
        c.send(Message("clipboard", ["text": .text(String(repeating: "b", count: 100_000))]))
        #expect(await until { r.notes.texts.withLock { $0.map(\.count) } == [100_000] })
        #expect(r.input.got.count == 3)
        await r.host.stop()
        #expect(await until { r.notes.shown.withLock { $0 } == ["Phone", "-"] })
    }
    @Test func keysAreReleasedOnACutLineAndTheListSaysWho() async throws {
        let r = try await Rig { $0.ping = 0.2; $0.dead = 0.8 }, d = try await r.paired()
        let (c, _) = try await r.session(d.token)
        for i in [RemoteInput.key("ShiftLeft", down: true), .button(.left, down: true, x: 0.5, y: 0.5)] { c.send(i.message) }
        #expect(await until { r.input.got.count == 2 })
        // nobody reads or answers any more: the host hears nothing and gives up
        #expect(await until(3) { r.input.got.count == 4 })
        #expect(Set(r.input.got.dropFirst(2).map { "\($0)" }) == ["\(RemoteInput.key("ShiftLeft", down: false))", "\(RemoteInput.button(.left, down: false, x: 0.5, y: 0.5))"])
        #expect(await until { await r.host.status.viewer == nil })
        let past = await r.host.status.past
        #expect(past.count == 1 && past[0].name == "Phone" && past[0].ended != nil)
        c.cancel()
        await r.host.stop()
    }
    @Test func localHandsWinAndInputsAreLimited() async throws {
        let r = try await Rig(), d = try await r.paired()
        let (c, _) = try await r.session(d.token)
        c.send(RemoteInput.key("KeyA", down: true).message)
        #expect(await until { r.input.got.count == 1 })
        r.input.local.withLock { $0 = 0.5 }
        c.send(RemoteInput.text("no").message)
        c.send(RemoteInput.key("KeyA", down: false).message)
        #expect(await until { r.input.got.count == 2 })
        #expect(r.input.got.last == .key("KeyA", down: false))
        r.input.local.withLock { $0 = 100 }
        try await Task.sleep(for: .seconds(1.1))
        for i in 0..<900 { c.send(RemoteInput.scroll(dx: 0, dy: Double(i % 9)).message) }
        c.send(Message("bye"))
        #expect(await until { await r.host.status.viewer == nil })
        #expect(r.input.got.count <= 2 + 500 && r.input.got.count > 400)
        await r.host.stop()
    }
    @Test func busyTakeOverAndNoIndicator() async throws {
        let r = try await Rig(), a = try await r.paired("A"), b = try await r.paired("B")
        let (first, _) = try await r.session(a.token)
        first.send(RemoteInput.key("KeyA", down: true).message)
        #expect(await until { r.input.got.count == 1 })
        #expect(try await r.session(b.token).1["code"]?.text == "busy")
        try await Task.sleep(for: .seconds(1.1))
        async let bye = first.nextMessage()
        let (second, w) = try await r.session(b.token, ["take_over": true])
        #expect(try await bye.t == "bye" && w.t == "welcome" && r.input.got.last == .key("KeyA", down: false))
        #expect(await r.host.status.viewer?.name == "B")
        #expect(r.notes.shown.withLock { $0.last } == "B")
        try await r.host.remove(b.id)
        #expect(await second.ends())
        r.notes.willing.withLock { $0 = false }
        #expect(try await r.session(a.token).1.t == "error")
        await r.host.stop()
    }
    @Test func whatTheOwnerDecidesHoldsWhenNothingCanBeSaved() async throws {
        let r = try await Rig(), a = try await r.paired("A"), b = try await r.paired("B"), files = FileManager.default
        let (first, _) = try await r.session(a.token)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: r.folder.url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: r.folder.url.path) }
        await #expect(throws: Problem.notSaved) { try await r.host.set([.see], for: a.id) }
        first.send(RemoteInput.key("KeyA", down: true).message)
        await #expect(throws: Problem.notSaved) { try await r.host.remove(a.id) }
        #expect(await first.ends() && r.input.got.isEmpty)
        #expect(await r.host.status.devices.map(\.id) == [b.id])
        #expect(try await r.session(a.token).1["code"]?.text == "unauthorized")
        try await Task.sleep(for: .seconds(1.1))
        let (second, _) = try await r.session(b.token)
        await #expect(throws: Problem.notSaved) { try await r.host.turnOff() }
        #expect(await second.ends())
        let s = await r.host.status
        #expect(!s.isOn && s.port == nil && s.viewer == nil)
        await #expect(throws: Problem.notSaved) { try await r.host.turnOn() }
        #expect(await !r.host.status.isOn)
    }
    @Test func aSlowViewerGetsFewButTheNewest() async throws {
        let r = try await Rig(), d = try await r.paired()
        let (c, _) = try await r.session(d.token)
        c.send(Message("view", ["screen": "1", "max_side": 800, "quality": 60, "fps": 30]))
        let (h, _) = try await c.picture()
        #expect(h.whole && h.last && h.width == 800 && h.height == 450 && r.screen.setup?.fps == 30)
        for n in 1...30 { r.screen.show(n); try await Task.sleep(for: .milliseconds(20)) }
        let (h2, _) = try await c.picture()
        #expect(h2.number == 2 && !h2.whole && h2.w == 32)
        c.send(Message("seen", ["number": 1]))
        let (h3, n3) = try await c.picture()
        #expect(h3.number == 3 && n3 == "30")
        // the same again is not sent, the next one is
        c.send(Message("seen", ["number": 3]))
        r.screen.show(30)
        try await Task.sleep(for: .milliseconds(100))
        r.screen.show(31)
        #expect(try await c.picture().1 == "31")
        c.send(Message("pause"))
        #expect(await until { r.screen.setup == nil })
        await r.host.stop()
    }
    @Test func lockedShowsAndTakesNothing() async throws {
        let r = try await Rig(), d = try await r.paired()
        r.screen.lock(true)
        let (c, w) = try await r.session(d.token)
        #expect(w["state"]?.text == "locked")
        c.send(Message("view", ["screen": "1"]))
        c.send(RemoteInput.text("password").message)
        try await Task.sleep(for: .milliseconds(200))
        #expect(r.screen.setup == nil && r.input.got.isEmpty)
        r.screen.lock(false)
        #expect(try await c.nextMessage()["state"]?.text == "open")
        #expect(try await c.picture().0.whole)
        await r.host.stop()
    }
    @Test func aRemovedDeviceWakesNothingMore() async throws {
        let r = try await Rig(), d = try await r.paired(), (c, _) = try await r.session(d.token, ["for": "wake"])
        let id = try #require(await r.host.status.devices.first?.id)
        try await r.host.remove(id)
        c.send(Message("remember", ["name": "PC", "mac": "aa:bb:cc:dd:ee:02"]))
        c.send(Message("wake", ["mac": "aa:bb:cc:dd:ee:01"]))
        var heard: [String] = []
        while heard.allSatisfy({ $0 == "bye" }), let m = try? await c.nextMessage() { heard.append(m.t) }
        #expect(heard.isEmpty || heard == ["bye"], "its line is closed")
        #expect(r.notes.packets.withLock { $0.isEmpty })
        #expect(await r.host.status.wakeTargets.isEmpty)
        await r.host.stop()
    }
    @Test func wakesOnlyKnownComputers() async throws {
        let r = try await Rig { $0.wakePause = 0.3 }, d = try await r.paired()
        let (c, w) = try await r.session(d.token, ["for": "wake"])
        #expect(w["rights"] == [] && w["screens"] == [] && r.notes.shown.withLock { $0.isEmpty })
        func say(_ m: Message) async throws -> String? { c.send(m); let a = try await c.nextMessage(); return a["code"]?.text ?? a.t }
        #expect(try await say(Message("wake", ["mac": "aa:bb:cc:dd:ee:02"])) == "unauthorized")
        #expect(try await say(Message("wake", ["mac": "aa:bb:cc:dd:ee:01"])) == "woken")
        #expect(try await say(Message("remember", ["name": "PC", "mac": "AA-BB-CC-DD-EE-02"])) == "remembered")
        #expect(try await say(Message("wake", ["mac": "aa:bb:cc:dd:ee:02"])) == "busy")
        try await Task.sleep(for: .milliseconds(350))
        #expect(try await say(Message("wake", ["mac": "aa:bb:cc:dd:ee:02"])) == "woken")
        #expect(r.notes.packets.withLock { $0 } == ["aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02"].map { MagicPacket.make($0)! })
        await r.host.stop()
    }
}
