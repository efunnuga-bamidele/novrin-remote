import Carbon.HIToolbox
import CoreGraphics

/// W3C `KeyboardEvent.code` names and the places of the same keys on a Mac.
enum KeyPlaces {
    static let all: [String: UInt16] = {
        var k: [String: UInt16] = [
            "Minus": 27, "Equal": 24, "BracketLeft": 33, "BracketRight": 30, "Backslash": 42, "Semicolon": 41, "Quote": 39, "Backquote": 50, "Comma": 43, "Period": 47, "Slash": 44,
            "IntlBackslash": 10, "IntlYen": 93, "IntlRo": 94, "Lang1": 104, "Lang2": 102, "Space": 49, "Enter": 36, "Tab": 48, "Backspace": 51, "Escape": 53, "Delete": 117, "Insert": 114, "Help": 114,
            "Home": 115, "End": 119, "PageUp": 116, "PageDown": 121, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126, "ContextMenu": 110, "PrintScreen": 105, "ScrollLock": 107, "Pause": 113,
            "ShiftLeft": 56, "ShiftRight": 60, "ControlLeft": 59, "ControlRight": 62, "AltLeft": 58, "AltRight": 61, "MetaLeft": 55, "MetaRight": 54, "CapsLock": 57, "Fn": 63,
            "NumLock": 71, "NumpadEnter": 76, "NumpadAdd": 69, "NumpadSubtract": 78, "NumpadMultiply": 67, "NumpadDivide": 75, "NumpadDecimal": 65, "NumpadEqual": 81, "NumpadComma": 95,
        ]
        for (c, v) in zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ", [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6] as [UInt16]) { k["Key\(c)"] = v }
        for (i, v) in ([29, 18, 19, 20, 21, 23, 22, 26, 28, 25] as [UInt16]).enumerated() { k["Digit\(i)"] = v }
        for (i, v) in ([82, 83, 84, 85, 86, 87, 88, 89, 91, 92] as [UInt16]).enumerated() { k["Numpad\(i)"] = v }
        for (i, v) in ([122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90] as [UInt16]).enumerated() { k["F\(i + 1)"] = v }
        return k
    }()
    /// The key at the upper left and the one beside the left Shift. European (ISO) Mac keyboards number them the other way round.
    static func turned(_ code: UInt16, isISO: Bool) -> UInt16 {
        switch code { case 10 where isISO: 50; case 50 where isISO: 10; default: code }
    }
    static func code(_ name: String, isISO: Bool) -> UInt16? { all[name].map { turned($0, isISO: isISO) } }
    /// The general bit, and the one that says which of the two it is.
    static let modifiers: [UInt16: CGEventFlags] = [
        56: [.maskShift, .init(rawValue: 0x2)], 60: [.maskShift, .init(rawValue: 0x4)], 59: [.maskControl, .init(rawValue: 0x1)], 62: [.maskControl, .init(rawValue: 0x2000)],
        58: [.maskAlternate, .init(rawValue: 0x20)], 61: [.maskAlternate, .init(rawValue: 0x40)], 55: [.maskCommand, .init(rawValue: 0x8)], 54: [.maskCommand, .init(rawValue: 0x10)], 63: .maskSecondaryFn,
    ]
    /// What a real key of this place brings along by itself.
    static func own(_ code: UInt16) -> CGEventFlags {
        switch code {
        case 123...126: [.maskNumericPad, .maskSecondaryFn]
        case 65, 67, 69, 71, 75, 76, 78, 81...89, 91, 92, 95: .maskNumericPad
        case 64, 79, 80, 90, 96...101, 103, 105...107, 109...111, 113...122: .maskSecondaryFn
        default: []
        }
    }
}

/// From the keys of this Mac to the names that travel.
public enum KeyNames {
    /// Where two names share a place, the one that a Mac keyboard has there. Fn stays here: it already turns other keys into what they send.
    private static let names = Dictionary(uniqueKeysWithValues: KeyPlaces.all.filter { !["Help", "PrintScreen", "ScrollLock", "Pause", "Fn"].contains($0.key) }.map { ($1, $0) })
    public static func name(_ code: UInt16, isISO: Bool = false) -> String? { names[KeyPlaces.turned(code, isISO: isISO)] }
    /// By the type that every key event carries.
    public static func isISO(keyboardType: Int64) -> Bool { Int(KBGetLayoutType(Int16(truncatingIfNeeded: keyboardType))) == kKeyboardISO }
    /// Whether this modifier went down, by the flags of its event. Nil when the key is none.
    public static func isDown(_ code: UInt16, flags: UInt) -> Bool? {
        guard let m = KeyPlaces.modifiers[code]?.rawValue else { return nil }
        // Which of the two it is; some made-up keyboards do not say
        let sides: UInt64 = 0x207F, now = UInt64(flags)
        return now & sides == 0 ? now & m != 0 : now & m & sides != 0
    }
}
