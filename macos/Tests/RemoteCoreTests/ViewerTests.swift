import CoreGraphics
import Foundation
import Network
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// A computer that notes what it hears and sends what the test wants.
final class Puppet: Sendable {
    let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), heard = OSAllocatedUnfairLock<[Message]>(initialState: []), line = OSAllocatedUnfairLock<Channel?>(initialState: nil)
    let address: Address, fingerprint: String
    private let listener: NWListener
    init(_ system: String = "mac") async throws {
        let me = try HostIdentity.load(from: folder), p = Channel.hosting(me)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        (listener, fingerprint) = (l, me.fingerprint)
        l.newConnectionHandler = { [heard, line] c in
            let channel = Channel(c, FrameReader())
            line.withLock { $0 = channel }
            _ = Task {
                try await channel.start()
                while true {
                    let m = try await channel.nextMessage()
                    heard.withLock { $0.append(m) }
                    if m.t == "hello" { channel.send(Message("welcome", ["system": .text(system), "rights": ["see", "control"], "screens": [], "mac": [], "state": "open"])) }
                    if m.t == "remember" { channel.send(Message("remembered")) }
                }
            }
        }
        l.start(queue: .global())
        _ = await until { l.port.map { $0.rawValue != 0 } ?? false }
        address = Address(host: "127.0.0.1", port: Int(try #require(l.port).rawValue))!
    }
    deinit { listener.cancel(); line.withLock { $0?.cancel() }; try? FileManager.default.removeItem(at: folder.url) }
    func computer(_ name: String, _ system: String = "mac", macs: [String] = []) -> Computer { Computer(id: UUID(), name: name, address: address, fingerprint: fingerprint, system: system, macs: macs) }
    func picture(_ n: UInt32, _ w: Int, _ h: Int, whole: Bool = true, last: Bool = true, part: (x: Int, y: Int, w: Int, h: Int)? = nil, jpeg: Data? = nil) {
        let p = part ?? (0, 0, w, h)
        line.withLock { $0 }?.send(.picture(PictureHeader(number: n, screen: 0, whole: whole, last: last, width: UInt16(w), height: UInt16(h), x: UInt16(p.x), y: UInt16(p.y), w: UInt16(p.w), h: UInt16(p.h), ms: 0), jpeg: jpeg ?? greyJPEG(Int(n), p.w, p.h)))
    }
    var seen: [Int] { heard.withLock { $0.filter { $0.t == "seen" }.compactMap { $0["number"]?.int } } }
    var views: Int { heard.withLock { $0.filter { $0.t == "view" }.count } }
}
/// A list that is there already, without pairing.
@MainActor func listed(_ all: [Computer], in folder: AppFolder, _ change: (inout Timing) -> Void = { _ in }) throws -> Computers {
    var t = Timing()
    change(&t)
    try JSONStore<[Computer]>(folder: folder, name: "computers.json").save(all)
    let tokens = MemoryTokens()
    for c in all { tokens.save(Token.make(), for: c.id) }
    return Computers(folder: folder, tokens: tokens, name: "Me", timing: t)
}
func grey(_ i: CGImage?, _ x: Int, _ y: Int) -> Int {
    guard let i, let p = i.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return -1 }
    var b = [UInt8](repeating: 0, count: 4)
    CGContext(data: &b, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(p, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Int(b[0])
}
func near(_ a: Int, _ b: Int) -> Bool { abs(a - b) < 4 }
extension ViewerSession { var over: Bool { if case .ended = state { true } else { false } } }

@Suite(.serialized) @MainActor struct ViewerTests {
    @Test func partsJoinAndABrokenPictureHeals() async throws {
        let r = try await Rig(), (all, c) = try await r.viewer { $0.mend = 0.3 }
        r.screen.s.withLock { $0.real = true }
        let s = ViewerSession(all, c.id, clipboard: r.notes, view: ViewWish(side: 800))
        s.connect()
        #expect(await until { s.picture != nil } && s.state == .open && s.picture?.width == 800 && s.screen?.id == "1" && s.mayControl)
        r.screen.show(200)
        // from the top left, as on the screen
        #expect(await until { near(grey(s.picture, 20, 20), 200) } && near(grey(s.picture, 60, 60), 0) && near(grey(s.picture, 20, 430), 0))
        r.screen.show(99)
        try await Task.sleep(for: .milliseconds(150))
        r.screen.show(120)
        #expect(await until { near(grey(s.picture, 60, 60), 120) })
        await s.close()
        #expect(await until { await r.host.status.viewer == nil } && s.over)
        await r.host.stop()
    }
    @Test func aCutLineComesBackWithTheSameView() async throws {
        let r = try await Rig(), (all, c) = try await r.viewer { $0.again = 0.1; $0.reconnect = 3 }, relay = try Relay(to: r.address.port)
        r.screen.s.withLock { $0.real = true }
        try all.move(c.id, to: "127.0.0.1:\(relay.port)")
        let s = ViewerSession(all, c.id, clipboard: r.notes)
        s.connect()
        #expect(await until { s.picture != nil })
        s.show(ViewWish(screen: "1", side: 640, quality: 50, fps: 10))
        #expect(await until { r.screen.setup?.width == 640 })
        s.send(.key("KeyA", down: true))
        #expect(await until { r.input.got.last == .key("KeyA", down: true) })
        relay.cut()
        #expect(await until { s.state == .again && r.screen.setup == nil } && s.picture != nil)
        var second: Relay?
        #expect(await until { second = try? Relay(to: r.address.port, port: relay.port); return second != nil })
        #expect(await until { s.state == .open && r.screen.setup?.width == 640 && r.screen.setup?.fps == 10 })
        r.screen.show(150)
        #expect(await until { near(grey(s.picture, 20, 20), 150) } && r.input.got.last == .key("KeyA", down: false))
        // and when it never comes back, it says so
        second?.cut()
        #expect(await until { s.state == .again })
        #expect(await until { s.over } && s.state != .ended(Problem.notReached.text))
        await r.host.stop()
    }
    @Test func afterGoodbyeItStaysAway() async throws {
        let r = try await Rig(), (all, c) = try await r.viewer { $0.again = 0.1 }, s = ViewerSession(all, c.id, clipboard: r.notes)
        s.connect()
        #expect(await until { s.state == .open })
        await r.host.disconnect()
        #expect(await until { s.state != .open })
        try await Task.sleep(for: .milliseconds(600))
        #expect(s.state == .ended("The connection was ended at Test Mac.") && all.problems.isEmpty)
        #expect(await r.host.status.past.count == 1)
        s.connect()
        #expect(await until { s.state == .open })
        try await r.host.remove(try #require(await r.host.status.devices.first).id)
        #expect(await until { s.over } && s.state == .ended(Problem.tokenRefused.text) && all.problems == [c.id: .tokenRefused])
        await r.host.stop()
        // a first try that fails is not repeated
        s.connect()
        #expect(await until { s.over } && s.state == .ended(Problem.notReached.text))
    }
    @Test func busyIsAQuestion() async throws {
        let r = try await Rig(), (one, a) = try await r.viewer("A") { $0.again = 0.1 }, (two, b) = try await r.viewer("B")
        let first = ViewerSession(one, a.id, clipboard: r.notes), second = ViewerSession(two, b.id, clipboard: r.notes)
        first.connect()
        #expect(await until { first.state == .open })
        second.connect()
        #expect(await until { second.state == .busy })
        try await Task.sleep(for: .seconds(1.1))
        #expect(first.state == .open && second.state == .busy)
        second.connect(takeOver: true)
        #expect(await until { second.state == .open && first.over } && first.state == .ended("Another of your devices took over."))
        await second.close()
        await r.host.stop()
    }
    @Test func slowDrawingSkipsButAnswersAll() async throws {
        let p = try await Puppet(), c = p.computer("P"), s = ViewerSession(try listed([c], in: p.folder), c.id, clipboard: Notes())
        var drawn: [Int] = []
        s.present = { drawn.append(grey($0, 1, 1)); try? await Task.sleep(for: .milliseconds(300)) }
        s.connect()
        #expect(await until { p.views == 1 })
        for n in 1...5 { p.picture(UInt32(n), 64, 64, whole: n == 1) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(p.seen.isEmpty)
        #expect(await until { p.seen == [1, 2, 3, 4, 5] } && drawn.count == 2 && near(drawn[1], 5))
        await s.close()
    }
    @Test func gapsBrokenOnesAndAbsurdSizes() async throws {
        let p = try await Puppet(), c = p.computer("P"), s = ViewerSession(try listed([c], in: p.folder) { $0.mend = 0.6 }, c.id, clipboard: Notes())
        s.connect()
        #expect(await until { p.views == 1 })
        p.picture(1, 64, 64)
        // two parts, shown only when both are there
        p.picture(2, 64, 64, whole: false, last: false, part: (0, 0, 16, 16), jpeg: greyJPEG(100, 16, 16))
        #expect(await until { p.seen == [1] })
        try await Task.sleep(for: .milliseconds(50))
        #expect(near(grey(s.picture, 4, 4), 1))
        p.picture(2, 64, 64, whole: false, part: (32, 32, 16, 16), jpeg: greyJPEG(180, 16, 16))
        #expect(await until { p.seen == [1, 2] } && near(grey(s.picture, 4, 4), 100) && near(grey(s.picture, 40, 40), 180) && near(grey(s.picture, 60, 4), 1))
        // number 3 is missing; answered at once, asked for a whole one only once
        for n: UInt32 in 4...6 { p.picture(n, 64, 64, whole: false, part: (0, 0, 16, 16)) }
        #expect(await until(0.4) { p.seen == [1, 2, 4, 5, 6] && p.views == 2 })
        #expect(await until(2) { p.views == 3 } && near(grey(s.picture, 4, 4), 100))
        p.picture(7, 9000, 16, jpeg: greyJPEG(7, 9000, 16))
        p.picture(8, 65535, 65535, jpeg: greyJPEG(8, 16, 16))
        #expect(await until { p.seen.last == 8 } && s.picture?.width == 64 && s.state == .open)
        p.picture(9, 32, 32, jpeg: greyJPEG(90, 32, 32))
        #expect(await until { p.seen.last == 9 } && s.picture?.width == 32)
        let views = p.views
        try await Task.sleep(for: .milliseconds(800))
        #expect(p.views == views && Canvas.takes(8192, 4608) && !Canvas.takes(8192, 8192) && !Canvas.takes(65535, 65535))
        await s.close()
        #expect(p.heard.withLock { $0.last?.t } == "bye")
    }
    @Test func handsAndClipboard() async throws {
        let r = try await Rig({ @Sendable in $0.look = 0.05; $0.closing = 0.1 }), (all, c) = try await r.viewer(), mine = Notes(), s = ViewerSession(all, c.id, clipboard: mine)
        s.connect()
        #expect(await until { s.state == .open })
        for i in 0..<300 { s.send(.move(x: Double(i) / 300, y: 0.5)); if i % 100 == 99 { try await Task.sleep(for: .milliseconds(3)) } }
        s.send(.button(.left, down: true, x: 1, y: 0.5))
        #expect(await until { r.input.got.last == .button(.left, down: true, x: 1, y: 0.5) })
        #expect(r.input.got.count <= 8 && r.input.got.dropLast().last == .move(x: 299.0 / 300, y: 0.5))
        s.send(.key("ShiftLeft", down: true))
        s.releaseAll()
        s.releaseAll()
        #expect(await until { r.input.got.suffix(3) == [.key("ShiftLeft", down: true), .button(.left, down: false, x: 1, y: 0.5), .key("ShiftLeft", down: false)] })
        s.send(.text(String(repeating: "👋", count: 2500)))
        s.send(.lock)
        #expect(await until { r.input.got.last == .lock })
        #expect(r.input.got.suffix(4).dropLast().map { if case .text(let t) = $0 { t.unicodeScalars.count } else { 0 } } == [1000, 1000, 500])
        #expect(throws: Problem.notAllowed) { try s.sendClipboard() }
        try await r.host.set([.see, .control, .clipboard], for: try #require(await r.host.status.devices.first).id)
        #expect(await until { s.rights.contains(.clipboard) })
        mine.put("from here")
        try s.sendClipboard()
        #expect(await until { r.notes.get() == "from here" })
        r.notes.put("from there")
        try s.getClipboard()
        #expect(await until { mine.get() == "from there" })
        r.input.may.withLock { $0 = false }
        #expect(await until { !s.locked && !s.inputAllowed } && !s.mayControl && s.hint?.contains("does not allow control yet") == true)
        r.screen.lock(true)
        #expect(await until { s.locked } && s.hint?.contains("locked") == true)
        await s.close()
        await r.host.stop()
    }
}
