#if DEBUG
import AppKit
import SwiftUI

/// `NOVRIN_SNAPSHOT=out.png` draws the window (`NOVRIN_PANEL=1` the panel of the menu bar, `NOVRIN_PANEL=sign` the sign; their size is `smallest`) to a file and quits, without showing it. `NOVRIN_SIZE=1200x900` sets its size, `smallest` takes the smallest one people can make.
@MainActor enum Snapshot {
    static func runIfAsked(_ window: NSWindow) -> Bool {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["NOVRIN_SNAPSHOT"] else { return false }
        NSApp.setActivationPolicy(.accessory)
        window.setFrameAutosaveName("")
        let least = window.contentMinSize
        guard least.width > 0, least.height > 0 else { print("BAD  the window has no smallest size"); exit(1) }
        let size = e["NOVRIN_SIZE"] == "smallest" ? [least.width, least.height] : (e["NOVRIN_SIZE"] ?? "1200x740").split(separator: "x").compactMap { Double($0) }
        if size.count == 2 { window.setContentSize(NSSize(width: size[0], height: size[1])) }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        Task {
            try? await Task.sleep(for: .seconds(2))
            write(window, to: path)
            Demo.clean()
            exit(0)
        }
        return true
    }
    /// Holds the panel of the menu bar, in its own size.
    static func window(_ panel: some View) -> NSWindow {
        let host = NSHostingView(rootView: panel), w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.contentMinSize = host.fittingSize
        return w
    }
    static func write(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
