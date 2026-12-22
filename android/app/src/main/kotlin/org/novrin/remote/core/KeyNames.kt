package org.novrin.remote.core

/** The W3C `KeyboardEvent.code` names: keys by their place on the keyboard, whatever is printed on them. */
object KeyNames {
    // The ones an on-screen row of keys needs by name.
    const val ESCAPE = "Escape"
    const val TAB = "Tab"
    const val ENTER = "Enter"
    const val BACKSPACE = "Backspace"
    const val DELETE = "Delete"
    const val SPACE = "Space"
    const val META = "MetaLeft"
    const val CONTROL = "ControlLeft"
    const val ALT = "AltLeft"
    const val SHIFT = "ShiftLeft"
    const val UP = "ArrowUp"
    const val DOWN = "ArrowDown"
    const val LEFT = "ArrowLeft"
    const val RIGHT = "ArrowRight"
    const val HOME = "Home"
    const val END = "End"
    const val PAGE_UP = "PageUp"
    const val PAGE_DOWN = "PageDown"

    /** By the Linux number of the key, which Android gives as the scan code of a real keyboard's key event. */
    private val byScanCode: Map<Int, String> = buildMap {
        fun row(first: Int, names: String) = names.split(' ').forEachIndexed { i, name -> put(first + i, name) }
        fun letters(first: Int, letters: String) = letters.forEachIndexed { i, c -> put(first + i, "Key$c") }
        row(1, "Escape Digit1 Digit2 Digit3 Digit4 Digit5 Digit6 Digit7 Digit8 Digit9 Digit0 Minus Equal Backspace Tab")
        letters(16, "QWERTYUIOP")
        row(26, "BracketLeft BracketRight Enter ControlLeft")
        letters(30, "ASDFGHJKL")
        row(39, "Semicolon Quote Backquote ShiftLeft Backslash")
        letters(44, "ZXCVBNM")
        row(51, "Comma Period Slash ShiftRight NumpadMultiply AltLeft Space CapsLock F1 F2 F3 F4 F5 F6 F7 F8 F9 F10 NumLock ScrollLock")
        row(71, "Numpad7 Numpad8 Numpad9 NumpadSubtract Numpad4 Numpad5 Numpad6 NumpadAdd Numpad1 Numpad2 Numpad3 Numpad0 NumpadDecimal")
        row(86, "IntlBackslash F11 F12 IntlRo")
        row(92, "Convert KanaMode NonConvert")
        row(96, "NumpadEnter ControlRight NumpadDivide PrintScreen AltRight")
        row(102, "Home ArrowUp PageUp ArrowLeft ArrowRight End ArrowDown PageDown Insert Delete")
        put(117, "NumpadEqual")
        put(119, "Pause")
        row(121, "NumpadComma Lang1 Lang2 IntlYen MetaLeft MetaRight ContextMenu")
        row(183, "F13 F14 F15 F16 F17 F18 F19 F20 F21 F22 F23 F24")
    }

    val all: Set<String> = byScanCode.values.toSet()

    /** Null for keys without a place that every keyboard shares, and for 0, which on-screen keyboards give. */
    fun ofScanCode(code: Int): String? = byScanCode[code]
}
