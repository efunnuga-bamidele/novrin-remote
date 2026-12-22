import AppKit
import IOKit.pwr_mgt
import os

/// Thin layer: talks to macOS and decides nothing. It runs in no test.
struct RealHands: HandSystem {
    private final class Box { let heard: @Sendable (Int64) -> Void; var port: CFMachPort?; init(_ h: @escaping @Sendable (Int64) -> Void) { heard = h } }
    private let tap = OSAllocatedUnfairLock<(port: CFMachPort, source: CFRunLoopSource, box: Box)?>(uncheckedState: nil)
    private let source: OSAllocatedUnfairLock<CGEventSource?> = {
        let s = CGEventSource(stateID: .privateState)
        // otherwise the mouse and keyboard here would be dead for a moment after each event
        s?.localEventsSuppressionInterval = 0
        return OSAllocatedUnfairLock(uncheckedState: s)
    }()

    var mayControl: Bool { AXIsProcessTrusted() }
    /// The type that the events made here carry: macOS reads their key codes by it.
    var isISO: Bool { source.withLockUnchecked { $0.map { KeyNames.isISO(keyboardType: Int64($0.keyboardType)) } ?? false } }
    func displays() -> [Display] { RealScreens.all() }
    func post(_ events: [HandEvent]) { source.withLockUnchecked { s in for e in events { e.event(s)?.post(tap: .cghidEventTap) } } }

    func listen(_ heard: @escaping @Sendable (Int64) -> Void) -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel]
        let box = Box(heard)
        let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: types.reduce(0) { $0 | 1 << CGEventMask($1.rawValue) }, callback: { _, type, e, me in
            let box = Unmanaged<Box>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let p = box.port { CGEvent.tapEnable(tap: p, enable: true) } } else { box.heard(e.getIntegerValueField(.eventSourceUserData)) }
            return Unmanaged.passUnretained(e)
        }, userInfo: Unmanaged.passUnretained(box).toOpaque())
        guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        box.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        tap.withLockUnchecked { $0 = (port, source, box) }
        return true
    }
    func stopListening() {
        guard let t = tap.withLockUnchecked({ t in defer { t = nil }; return t }) else { return }
        CGEvent.tapEnable(tap: t.port, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), t.source, .commonModes)
        CFMachPortInvalidate(t.port)
        // a call may still be on its way on the main thread
        nonisolated(unsafe) let box = t.box
        DispatchQueue.main.async { box.port = nil }
    }
    func lock() -> Bool {
        // no public call locks the screen at once
        guard let f = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY).flatMap({ dlsym($0, "SACLockScreenImmediate") }) else { return false }
        return unsafeBitCast(f, to: (@convention(c) () -> Int32).self)() == 0
    }
    func sleep() {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard port != 0 else { return }
        IOPMSleepSystem(port)
        IOServiceClose(port)
    }
}

/// What the owner has to allow once. Looking is free; `ask` and `openSettings` only when the owner pressed a button for it.
public enum MacPermission: Sendable, CaseIterable {
    case screen, control
    public var isGiven: Bool { switch self { case .screen: CGPreflightScreenCaptureAccess(); case .control: AXIsProcessTrusted() } }
    @MainActor public func ask() {
        switch self {
        case .screen: CGRequestScreenCaptureAccess()
        case .control: _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }
    @MainActor public func openSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + (self == .screen ? "ScreenCapture" : "Accessibility"))!) }
}
