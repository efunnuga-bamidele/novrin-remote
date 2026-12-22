import CoreVideo
import Foundation
import ImageIO
import os
@testable import RemoteCore
import Testing

func buffer(_ w: Int, _ h: Int, _ px: [UInt32]) -> MacShot {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &b)
    CVPixelBufferLockBaseAddress(b!, [])
    let row = CVPixelBufferGetBytesPerRow(b!), base = CVPixelBufferGetBaseAddress(b!)!
    for y in 0..<h { px.withUnsafeBytes { _ = memcpy(base + y * row, $0.baseAddress! + y * w * 4, w * 4) } }
    CVPixelBufferUnlockBaseAddress(b!, [])
    return MacShot(buffer: b!)
}
final class FakeScreens: ScreenSystem, Capture {
    struct S { var may = true, displays = [Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 320, height: 200), scale: 2, main: true)], log: [String] = [], news: AsyncStream<ScreenNews>.Continuation?, deliver: (@Sendable (any Shot) -> Void)?, stopped: (@Sendable (Bool) -> Void)? }
    let s = OSAllocatedUnfairLock(initialState: S())
    var log: [String] { s.withLock { $0.log } }
    func note(_ x: String) { s.withLock { $0.log.append(x) } }
    var mayCapture: Bool { s.withLock { $0.may } }
    var isLocked: Bool { false }
    func displays() -> [Display] { s.withLock { $0.displays } }
    func names() async -> [UInt32: String] { [1: "Main"] }
    func news() -> AsyncStream<ScreenNews> { let (a, c) = AsyncStream<ScreenNews>.makeStream(); s.withLock { $0.news = c }; return a }
    func keepAwake(_ on: Bool) { note("awake \(on)") }
    func capture(_ d: UInt32, _ p: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void, stopped: @escaping @Sendable (Bool) -> Void) async throws -> any Capture { note("start \(d) \(p.width)x\(p.height) \(p.fps)"); s.withLock { ($0.deliver, $0.stopped) = (deliver, stopped) }; return self }
    func change(fps: Int) async throws { note("fps \(fps)") }
    func stop() async { note("stop") }
}

struct MacScreenTests {
    @Test func patchedPicturesAreTheNewestWhateverWasDropped() {
        var g = SystemRandomNumberGenerator()
        for (w, h) in [(100, 70), (64, 64), (333, 41)] { for _ in 0..<10 {
            let first = (0..<w * h).map { _ in UInt32.random(in: 0...9, using: &g) }
            var px = first
            func touch() { px[Int.random(in: 0..<w * h, using: &g)] = 77 }
            touch(); let dropped = buffer(w, h, px)
            touch(); let new = buffer(w, h, px), old = buffer(w, h, first), parts = new.changes(since: old)
            var seen = first
            for p in parts { for y in p.y..<p.y + p.h { for x in p.x..<p.x + p.w { seen[y * w + x] = px[y * w + x] } } }
            #expect(seen == px && parts.count <= 2 && parts.allSatisfy { $0.area <= 32 * 32 * 2 } && !dropped.changes(since: old).isEmpty)
            #expect(new.changes(since: buffer(w, h, px)).isEmpty)
        } }
        var px = [UInt32](repeating: 0, count: 200 * 200)
        let old = buffer(200, 200, px)
        for y in 40..<150 { for x in 70..<130 { px[y * 200 + x] = 1 } }
        #expect(buffer(200, 200, px).changes(since: old) == [PixelRect(x: 64, y: 32, w: 96, h: 128)])
        #expect(old.changes(since: buffer(10, 10, px)) == [PixelRect(x: 0, y: 0, w: 200, h: 200)])
    }
    @Test func jpegsShowTheirPartAndStayInTheLimit() throws {
        var px = [UInt32](repeating: 0xFF00_00FF, count: 100 * 100)
        for y in 50..<100 { for x in 50..<100 { px[y * 100 + x] = 0xFFFF_0000 } }
        let j = try #require(buffer(100, 100, px).jpeg(PixelRect(x: 60, y: 60, w: 32, h: 16), quality: 80))
        let image = try #require(CGImageSourceCreateWithData(j as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        var out = [UInt8](repeating: 0, count: 4)
        CGContext(data: &out, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(image.width == 32 && image.height == 16 && out[0] > 240 && out[2] < 15)
        let noise = buffer(256, 256, (0..<65536).map { _ in .random(in: 0...UInt32.max) }), all = PixelRect(x: 0, y: 0, w: 256, h: 256)
        let free = try #require(noise.jpeg(all, quality: 90)).count
        #expect(try #require(noise.jpeg(all, quality: 90, limit: free / 2)).count <= free / 2)
        #expect(noise.jpeg(all, quality: 90, limit: 100) == nil && noise.jpeg(PixelRect(x: 250, y: 0, w: 7, h: 1), quality: 50) == nil)
    }
    @Test func screensInOrderAndPointsStayOnThem() {
        let main = Display(id: 5, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, main: true), left = Display(id: 2, bounds: CGRect(x: -1920, y: -200, width: 1920, height: 1080), scale: 1, main: false), right = Display(id: 3, bounds: CGRect(x: 1440, y: 0, width: 800, height: 600), scale: 1, main: false)
        let l = Display.list([right, left, main], names: [2: "DELL", 3: "DELL"])
        #expect(l.map(\.id) == ["5", "2", "3"] && l.map(\.name) == ["Screen 1", "DELL", "DELL (2)"] && l[0].width == 2880 && l[0].height == 1800)
        #expect(main.point(0.5, 0.5) == CGPoint(x: 720, y: 450) && left.point(0.25, 0) == CGPoint(x: -1440, y: -200))
        #expect(main.point(1, 1) == CGPoint(x: 1439.5, y: 899.5) && main.point(7, -7) == CGPoint(x: 1439.5, y: 0) && left.point(1, 2) == CGPoint(x: -1, y: 879))
        #expect(!RealScreens.locked(["kCGSSessionOnConsoleKey": true]) && RealScreens.locked(["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true]) && RealScreens.locked(["kCGSSessionOnConsoleKey": false]) && RealScreens.locked(nil))
    }
    @Test func awakeAndCapturingOnlyWhileAskedTo() async throws {
        let f = FakeScreens(), m = MacScreen(f), a = CaptureSetup(screen: "1", width: 320, height: 200, fps: 15)
        f.s.withLock { $0.may = false }
        await #expect(throws: Problem.noScreenPermission) { try await m.start(a) { _ in } }
        #expect(f.log.isEmpty)
        f.s.withLock { $0.may = true }
        let got = OSAllocatedUnfairLock<[ScreenChange]>(initialState: [])
        let listener = Task { for await c in m.changes() { got.withLock { $0.append(c) } } }
        #expect(await until { got.withLock { $0.count } == 2 })
        try await m.start(a) { _ in }
        try await m.start(CaptureSetup(screen: "1", width: 320, height: 200, fps: 4)) { _ in }
        try await m.start(CaptureSetup(screen: "1", width: 160, height: 100, fps: 4)) { _ in }
        await #expect(throws: (any Error).self) { try await m.start(CaptureSetup(screen: "9", width: 160, height: 100, fps: 4)) { _ in } }
        #expect(f.log == ["awake true", "start 1 320x200 15", "fps 4", "stop", "start 1 160x100 4", "stop"])
        try await m.start(a) { _ in }
        f.s.withLock { $0.displays = [] }
        f.s.withLock { $0.news }?.yield(.displays)
        f.s.withLock { $0.news }?.yield(.locked(true))
        #expect(await until { got.withLock { $0.suffix(2) } == [.screens([]), .locked(true)] })
        f.s.withLock { $0.stopped }?(true)
        f.s.withLock { $0.stopped }?(true)
        #expect(await until { got.withLock { $0.last } == .stopped(byOwner: true) } && got.withLock { $0.count } == 5)
        listener.cancel()
        #expect(await until { f.log.last == "awake false" })
        _ = m.changes()
        #expect(f.log.suffix(2) == ["awake true", "awake false"])
    }
}
