import AppKit
import IOKit.pwr_mgt
import os
@preconcurrency import ScreenCaptureKit

/// Thin layer: talks to macOS and decides nothing. It runs in no test.
struct RealScreens: ScreenSystem {
    private let awake = OSAllocatedUnfairLock<IOPMAssertionID?>(initialState: nil)
    var mayCapture: Bool { CGPreflightScreenCaptureAccess() }
    var isLocked: Bool { Self.locked(CGSessionCopyCurrentDictionary() as? [String: Any]) }
    /// Also when another user is at the screen, or nobody.
    static func locked(_ d: [String: Any]?) -> Bool { d?["CGSSessionScreenIsLocked"] as? Bool == true || d?["kCGSSessionOnConsoleKey"] as? Bool != true }

    func displays() -> [Display] { Self.all() }
    static func all() -> [Display] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).filter { CGDisplayIsAsleep($0) == 0 && CGDisplayMirrorsDisplay($0) == 0 }.map { id in
            let m = CGDisplayCopyDisplayMode(id)
            return Display(id: id, bounds: CGDisplayBounds(id), scale: m.map { Double($0.pixelWidth) / Double(max($0.width, 1)) } ?? 1, main: CGDisplayIsMain(id) != 0)
        }
    }
    @MainActor func names() async -> [UInt32: String] {
        Dictionary(NSScreen.screens.compactMap { s in (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { ($0.uint32Value, s.localizedName) } }, uniquingKeysWith: { a, _ in a })
    }
    func news() -> AsyncStream<ScreenNews> {
        let (stream, to) = AsyncStream<ScreenNews>.makeStream(), ear = Ear(to)
        to.onTermination = { _ in ear.close() }
        return stream
    }
    func keepAwake(_ on: Bool) {
        awake.withLock { a in
            if let old = a { IOPMAssertionRelease(old); a = nil }
            guard on else { return }
            var id = IOPMAssertionID(0), user = IOPMAssertionID(0)
            let why = "One of your devices sees this screen" as CFString
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), why, &id) == kIOReturnSuccess { a = id }
            IOPMAssertionDeclareUserActivity(why, kIOPMUserActiveLocal, &user)
        }
    }
    func capture(_ display: UInt32, _ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void, stopped: @escaping @Sendable (Bool) -> Void) async throws -> any Capture {
        guard let d = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays.first(where: { $0.displayID == display }) else { throw Problem.hostTrouble(nil) }
        let r = Recorder(setup, deliver, stopped)
        try await r.start(d)
        return r
    }
}

private final class Ear: NSObject, Sendable {
    private let to: AsyncStream<ScreenNews>.Continuation
    init(_ to: AsyncStream<ScreenNews>.Continuation) {
        self.to = to
        super.init()
        // at once: usually an app that is not in front hears this only later
        let far = DistributedNotificationCenter.default(), near = NSWorkspace.shared.notificationCenter
        far.addObserver(self, selector: #selector(locked), name: .init("com.apple.screenIsLocked"), object: nil, suspensionBehavior: .deliverImmediately)
        far.addObserver(self, selector: #selector(look), name: .init("com.apple.screenIsUnlocked"), object: nil, suspensionBehavior: .deliverImmediately)
        near.addObserver(self, selector: #selector(locked), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        near.addObserver(self, selector: #selector(look), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] { near.addObserver(self, selector: #selector(displays), name: n, object: nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(displays), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    func close() {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
    @objc func locked() { to.yield(.locked(true)) }
    /// The answer of the system may come a moment after its message.
    @objc func look() { for s in [0.0, 0.5, 2] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { [to] in to.yield(.locked(RealScreens().isLocked)) } } }
    @objc func displays() { to.yield(.displays) }
}

private final class Recorder: NSObject, Capture, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let setup: CaptureSetup, deliver: @Sendable (any Shot) -> Void, stopped: @Sendable (Bool) -> Void
    private var stream: SCStream?
    init(_ setup: CaptureSetup, _ deliver: @escaping @Sendable (any Shot) -> Void, _ stopped: @escaping @Sendable (Bool) -> Void) { (self.setup, self.deliver, self.stopped) = (setup, deliver, stopped) }
    private func configuration(_ fps: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        (c.width, c.height, c.showsCursor, c.scalesToFit) = (setup.width, setup.height, true, true)
        (c.pixelFormat, c.colorSpaceName) = (kCVPixelFormatType_32BGRA, CGColorSpace.sRGB)
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        // three may be held here: the last sent, the next and the newest
        c.queueDepth = 8
        return c
    }
    func start(_ d: SCDisplay) async throws {
        let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: configuration(setup.fps), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "org.novrin.remote.screen"))
        stream = s
        do { try await s.startCapture() } catch { stream = nil; throw error }
    }
    func change(fps: Int) async throws { try await stream?.updateConfiguration(configuration(fps)) }
    func stop() async { let s = stream; stream = nil; try? await s?.stopCapture() }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        guard type == .screen, let s = (info?[.status] as? Int).flatMap(SCFrameStatus.init), s == .complete || s == .started, let p = b.imageBuffer else { return }
        deliver(MacShot(buffer: p))
    }
    func stream(_ stream: SCStream, didStopWithError e: any Error) { self.stream = nil; stopped((e as? SCStreamError)?.code == .userStopped) }
}
