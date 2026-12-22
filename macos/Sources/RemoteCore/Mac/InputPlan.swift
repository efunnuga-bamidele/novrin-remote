import CoreGraphics
import Foundation

/// One event as it will be posted.
enum HandEvent: Sendable, Equatable {
    case move(CGPoint, dragging: MouseButton?, dx: Int, dy: Int, CGEventFlags)
    case button(MouseButton, down: Bool, CGPoint, clicks: Int, CGEventFlags)
    case scroll(x: Int, y: Int, CGEventFlags)
    case key(UInt16, down: Bool, again: Bool, CGEventFlags)
    case text(String, down: Bool)

    /// Marks what comes from a viewer, so that it is not taken for the hands of somebody here.
    static let mark: Int64 = 0x4E6F_7672_696E
    /// Made, not posted.
    func event(_ source: CGEventSource?) -> CGEvent? {
        let e: CGEvent?, flags: CGEventFlags
        func cg(_ b: MouseButton) -> CGMouseButton { switch b { case .left: .left; case .right: .right; case .middle: .center } }
        switch self {
        case .move(let p, let b, let dx, let dy, let f):
            let type: CGEventType = switch b { case nil: .mouseMoved; case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .middle: .otherMouseDragged }
            e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: cg(b ?? .left))
            e?.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
            e?.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
            flags = f
        case .button(let b, let down, let p, let clicks, let f):
            let type: CGEventType = switch b { case .left: down ? .leftMouseDown : .leftMouseUp; case .right: down ? .rightMouseDown : .rightMouseUp; case .middle: down ? .otherMouseDown : .otherMouseUp }
            e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: cg(b))
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            flags = f
        case .scroll(let x, let y, let f): (e, flags) = (CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: Int32(y), wheel2: Int32(x), wheel3: 0), f)
        case .key(let code, let down, let again, let f):
            e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            if again { e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            flags = f
        case .text(let s, let down):
            e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            let u = Array(s.utf16)
            e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            flags = []
        }
        e?.flags = flags
        e?.setIntegerValueField(.eventSourceUserData, value: Self.mark)
        return e
    }
}

/// Turns what a viewer does into events, and knows what is down.
struct InputPlan {
    /// The keyboard of this Mac is a European one. Stays the same for a session, so that every key comes up where it went down.
    var isISO = false
    private var keys: [UInt16] = [], buttons: [(button: MouseButton, clicks: Int)] = [], caps = false
    private var at: CGPoint?, rest = CGVector.zero

    private var flags: CGEventFlags { keys.reduce(caps ? .maskAlphaShift : []) { $0.union(KeyPlaces.modifiers[$1] ?? []) } }
    /// Somebody here moved the pointer.
    mutating func lostPlace() { at = nil }

    mutating func events(_ i: RemoteInput, on screen: Display?) -> [HandEvent] {
        switch i {
        case .move(let x, let y): return screen.map { go($0.point(x, y)) } ?? []
        case .button(let b, true, let x, let y, let clicks):
            guard let p = screen?.point(x, y) else { return [] }
            let first = go(p)
            buttons.removeAll { $0.button == b }
            buttons.append((b, clicks))
            return first + [.button(b, down: true, p, clicks: clicks, flags)]
        case .button(let b, false, let x, let y, _):
            // has to come up even when its screen is gone
            guard let i = buttons.firstIndex(where: { $0.button == b }), let p = screen?.point(x, y) ?? at ?? Optional(.zero) else { return [] }
            let first = go(p)
            return first + [.button(b, down: false, p, clicks: buttons.remove(at: i).clicks, flags)]
        case .scroll(let dx, let dy):
            func take(_ d: Double, _ r: inout CGFloat) -> Int { if d * r < 0 { r = 0 }; r += d; let n = r.rounded(.towardZero); r -= n; return Int(n) }
            let x = take(dx, &rest.dx), y = take(dy, &rest.dy)
            return x == 0 && y == 0 ? [] : [.scroll(x: x, y: y, flags)]
        case .key(let name, let down):
            guard let code = KeyPlaces.code(name, isISO: isISO) else { return [] }
            return key(code, down)
        case .text(let s): return Self.typing(s)
        case .lock, .sleep: return release()
        }
    }
    private mutating func go(_ p: CGPoint) -> [HandEvent] {
        guard p != at else { return [] }
        defer { at = p }
        return [.move(p, dragging: buttons.first?.button, dx: at.map { Int((p.x - $0.x).rounded()) } ?? 0, dy: at.map { Int((p.y - $0.y).rounded()) } ?? 0, flags)]
    }
    private mutating func key(_ code: UInt16, _ down: Bool) -> [HandEvent] {
        let held = keys.contains(code), modifier = KeyPlaces.modifiers[code] != nil || code == 57
        guard down || held, !(modifier && down && held) else { return [] }
        if down { if !held { keys.append(code) }; if code == 57 { caps.toggle() } } else { keys.removeAll { $0 == code } }
        return [.key(code, down: down, again: down && held, flags.union(KeyPlaces.own(code)))]
    }
    /// Everything that is down comes up, the modifiers last.
    mutating func release() -> [HandEvent] {
        var out: [HandEvent] = []
        for b in buttons { out.append(.button(b.button, down: false, at ?? .zero, clicks: b.clicks, flags)) }
        buttons = []
        for k in keys.filter({ KeyPlaces.modifiers[$0] == nil }) + keys.filter({ KeyPlaces.modifiers[$0] != nil }) { out += key(k, false) }
        (caps, rest) = (false, .zero)
        return out
    }
    /// At most 20 UTF-16 units go into one event. New lines and tabs are keys, or forms and terminals would not understand them.
    static func typing(_ s: String) -> [HandEvent] {
        var out: [HandEvent] = [], part = ""
        func flush() { if !part.isEmpty { out += [.text(part, down: true), .text(part, down: false)]; part = "" } }
        func press(_ code: UInt16) { flush(); out += [.key(code, down: true, again: false, []), .key(code, down: false, again: false, [])] }
        for c in s {
            switch c {
            case "\n", "\r", "\r\n": press(36)
            case "\t": press(48)
            case "\u{8}", "\u{7F}": press(51)
            default:
                if part.utf16.count + c.utf16.count > 20 { flush() }
                for u in c.unicodeScalars { if part.utf16.count + u.utf16.count > 20 { flush() }; part.unicodeScalars.append(u) }
            }
        }
        flush()
        return out
    }
}
