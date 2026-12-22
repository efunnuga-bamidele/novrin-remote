import AppKit
import SwiftUI

/// Every event for the windows and the menu bar panel comes through here first.
final class RemoteApp: NSApplication {
    var hands: RemoteHands?
    override func sendEvent(_ e: NSEvent) { if hands?.mayPass(e) ?? true { super.sendEvent(e) } }
}

/// Keeps the mouse and keys of a connected device off this app, or it could give itself more rights here. Only Disconnect stays open to it.
@MainActor final class RemoteHands {
    /// The same as `HandEvent.mark` of RemoteCore, which is not public. A test compares them.
    static let mark: Int64 = 0x4E6F_7672_696E
    /// The last event came from a device, not from somebody here.
    private(set) var wereLast = false
    /// It pressed Disconnect and has not let go yet.
    private var isPressing = false
    /// A click or key of a device was dropped.
    var refused: () -> Void = {}

    func mayPass(_ e: NSEvent) -> Bool { mayPass(e, in: e.window, at: e.locationInWindow) }
    func mayPass(_ e: NSEvent, in window: NSWindow?, at p: NSPoint) -> Bool {
        let hands: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        guard hands.contains(.init(type: e.type)) else { return true }
        wereLast = e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.mark
        guard wereLast else { return true }
        switch e.type {
        case .leftMouseDown:
            isPressing = window.map { Self.isDisconnect($0, p) } ?? false
            if isPressing { return true }
        case .leftMouseDragged where isPressing: return true
        case .leftMouseUp where isPressing: isPressing = false; return true
        default: break
        }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].contains(e.type) { refused() }
        return false
    }
    private static func isDisconnect(_ w: NSWindow, _ p: NSPoint) -> Bool {
        func has(_ v: NSView) -> Bool {
            // What is visible may be larger than the view itself
            if let d = v as? DisconnectPlace.Place { return d.isOn && !d.isHiddenOrHasHiddenAncestor && d.convert(d.visibleRect.intersection(d.bounds), to: nil).contains(p) }
            return v.subviews.contains(where: has)
        }
        // In the sign there is no other button
        return w is Sign.Bar || w.contentView.map(has) ?? false
    }
}

/// Lies behind a Disconnect button. Off while a question covers the page, or its buttons could be pressed there.
struct DisconnectPlace: NSViewRepresentable {
    final class Place: NSView {
        var isOn = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Place { Place() }
    func updateNSView(_ v: Place, context: Context) { v.isOn = context.environment.isEnabled }
}
