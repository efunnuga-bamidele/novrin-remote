import AppKit
import NovrinUI
import RemoteCore
import SwiftUI

/// Where the bars of the sign appear. Tests and examples have their own, so that nothing comes on the real screen.
@MainActor struct Stage {
    /// The free part of each screen.
    var screens: () -> [NSRect]
    /// Puts a bar in front, and says whether it is really there.
    var put: (NSPanel) -> Bool
    var remove: (NSPanel) -> Void

    static let real = Stage { NSScreen.screens.map(\.visibleFrame) } put: { p in
        p.orderFrontRegardless()
        // The window server knows best. About the app's own windows it may always be asked.
        let known = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(max(p.windowNumber, 0))) as? [[CFString: Any]]
        return p.isVisible && known?.first?[kCGWindowIsOnscreen] as? Bool == true
    } remove: { $0.orderOut(nil) }
    static let pretend = Stage { [NSRect(x: 0, y: 0, width: 1440, height: 875)] } put: { _ in true } remove: { _ in }
}

/// Says on every screen and every space who is connected, for as long as somebody is. There is no way to close it but Disconnect.
@MainActor final class Sign: Indicator {
    final class Bar: NSPanel {
        override var canBecomeKey: Bool { false }
        override func performClose(_ sender: Any?) {}
        override func performMiniaturize(_ sender: Any?) {}
    }
    private let stage: Stage, pause: Duration
    /// Ends the connection: the button in the bar, or because the sign cannot be shown any more.
    var disconnect: () async -> Void = {}
    private(set) var viewer: ConnectedViewer?
    private(set) var bars: [Bar] = []
    private var frames: [NSRect] = [], watch: Task<Void, Never>?

    /// `pause`: how often it looks whether the bars are still there.
    init(_ stage: Stage, pause: Duration = .seconds(1)) {
        (self.stage, self.pause) = (stage, pause)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { _ = self?.look() } }
    }

    func show(_ viewer: ConnectedViewer) async -> Bool {
        clear()
        self.viewer = viewer
        // The window server may need a moment
        var there = look()
        for _ in 0..<10 where !there {
            try? await Task.sleep(for: .milliseconds(50))
            guard self.viewer == viewer else { return false }
            there = look()
        }
        guard there else { clear(); return false }
        watch = Task { [weak self, pause] in
            var missed = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self else { return }
                missed = look() ? 0 : missed + 1
                // Screens come and go in a moment; what stays away is not a sign any more
                if missed >= 2 { missed = 0; await disconnect() }
            }
        }
        return true
    }
    func hide() async { clear() }
    private func clear() {
        watch?.cancel()
        bars.forEach(stage.remove)
        (viewer, bars, frames, watch) = (nil, [], [], nil)
    }

    /// One bar on every screen, made anew when the screens change. False when one of them is not there.
    @discardableResult private func look() -> Bool {
        guard let viewer else { return true }
        let now = stage.screens()
        if now != frames {
            bars.forEach(stage.remove)
            (frames, bars) = (now, now.map { bar(viewer, in: $0) })
        }
        return !bars.isEmpty && bars.map(stage.put).allSatisfy(\.self)
    }
    private func bar(_ viewer: ConnectedViewer, in screen: NSRect) -> Bar {
        let host = NSHostingView(rootView: SignView(viewer: viewer) { [weak self] in Task { await self?.disconnect() } }), size = host.fittingSize
        let b = Bar(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 6, width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        b.contentView = host
        (b.isOpaque, b.backgroundColor, b.hasShadow, b.isReleasedWhenClosed) = (false, .clear, true, false)
        (b.level, b.hidesOnDeactivate, b.canHide, b.isMovable) = (.screenSaver, false, false, false)
        b.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return b
    }
}

struct SignView: View {
    let viewer: ConnectedViewer
    let disconnect: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye.fill").foregroundStyle(Palette.pink.bright).accessibilityHidden(true)
            Text("\(viewer.name) sees this screen").font(.system(size: 13, weight: .semibold)).lineLimit(1).frame(maxWidth: 360).fixedSize()
            Button("Disconnect", action: disconnect).buttonStyle(.chip).accessibilityLabel("Disconnect \(viewer.name)")
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
        .background(LinearGradient(colors: [Palette.pink.main, Palette.pink.deep], startPoint: .top, endPoint: .bottom), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(0.35)))
        .foregroundStyle(.white).environment(\.palette, .pink).environment(\.colorScheme, .dark)
    }
}
