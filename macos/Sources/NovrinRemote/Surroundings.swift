import AppKit
import CoreGraphics
import ImageIO
import NovrinKit
import os
import RemoteCore

/// What the app asks of macOS itself. While something is tried out, all of it is pretended.
@MainActor @Observable final class Surroundings {
    let isPretend: Bool
    private(set) var opensAtLogin = false
    private(set) var loginProblem: String?
    private(set) var given: Set<MacPermission> = []
    private(set) var asked: Set<MacPermission> = []
    init(isPretend: Bool, given: Set<MacPermission> = Set(MacPermission.allCases)) {
        self.isPretend = isPretend
        if isPretend { self.given = given } else { look() }
    }

    /// Only looks: macOS asks nobody anything because of it.
    func look() {
        guard !isPretend else { return }
        let now = Set(MacPermission.allCases.filter(\.isGiven))
        if now != given { given = now }
        if opensAtLogin != LoginItem.isOn { opensAtLogin = LoginItem.isOn }
    }
    func setLogin(_ on: Bool) {
        loginProblem = nil
        guard !isPretend else { return opensAtLogin = on }
        do { try LoginItem.set(on) } catch { loginProblem = "macOS did not accept this: \(error.localizedDescription)" }
        if on, LoginItem.needsApproval { loginProblem = "Allow Novrin Remote in Login Items to finish."; LoginItem.openSettings() }
        opensAtLogin = LoginItem.isOn
    }
    /// Only from a button. macOS shows its own question once; after that only System Settings helps.
    func allow(_ p: MacPermission) {
        guard !isPretend else { return }
        if asked.insert(p).inserted { p.ask() } else { p.openSettings() }
    }
    func openSettings(_ p: MacPermission) { if !isPretend { p.openSettings() } }
    func copy(_ text: String) {
        guard !isPretend else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: Parts that touch nothing real

/// One plain pink picture.
struct PretendShot: Shot {
    let width, height: Int
    func changes(since earlier: any Shot) -> [PixelRect] { [] }
    func jpeg(_ part: PixelRect, quality: Int) -> Data? {
        guard let c = CGContext(data: nil, width: part.w, height: part.h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.setFillColor(CGColor(red: 0.75, green: 0.16, blue: 0.44, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: part.w, height: part.h))
        let d = NSMutableData()
        guard let i = c.makeImage(), let to = CGImageDestinationCreateWithData(d, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, i, nil)
        return CGImageDestinationFinalize(to) ? d as Data : nil
    }
}
final class PretendScreen: ScreenSource {
    let starts = OSAllocatedUnfairLock(initialState: 0)
    var mayCapture: Bool { true }
    var isLocked: Bool { false }
    func screens() async -> [ScreenInfo] { [ScreenInfo(id: "1", name: "Example", width: 1600, height: 900, main: true)] }
    func changes() -> AsyncStream<ScreenChange> { AsyncStream { _ in } }
    func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws { starts.withLock { $0 += 1 }; deliver(PretendShot(width: setup.width, height: setup.height)) }
    func stop() async {}
}
struct PretendInput: InputSink {
    var sinceLocalInput: Double { .infinity }
    var mayControl: Bool { true }
    func begin() {}
    func end() {}
    func send(_ input: RemoteInput, screen: String) {}
}
final class PretendClipboard: ClipboardSink {
    private let text = OSAllocatedUnfairLock<String?>(initialState: nil)
    func put(_ new: String) { text.withLock { $0 = new } }
    func get() -> String? { text.withLock { $0 } }
}
struct PretendSender: MagicSender { func send(_ packet: Data) -> Int { 1 } }
