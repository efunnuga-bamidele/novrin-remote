package org.novrin.remote.ui

import android.view.KeyEvent
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.novrin.remote.core.KeyNames

/** The keys of the row and of the on-screen keyboard. A modifier that was pressed waits for the next key. */
@Stable
class Keys(private val key: (name: String, down: Boolean) -> Unit, private val text: (String) -> Unit) {
    var waiting by mutableStateOf(emptySet<String>())
        private set

    fun toggle(modifier: String) { waiting = if (modifier in waiting) waiting - modifier else waiting + modifier }
    fun forget() { waiting = emptySet() }

    /** Down and up again, inside the modifiers that wait. */
    fun press(name: String) {
        val with = waiting.toList()
        forget()
        with.forEach { key(it, true) }
        key(name, true)
        key(name, false)
        with.asReversed().forEach { key(it, false) }
    }

    /** What the on-screen keyboard gives. Lines and tabs are keys, and so is one character after a modifier. */
    fun type(typed: String) {
        val single = typed.singleOrNull()?.let(::keyOf)
        if (waiting.isNotEmpty() && single != null) return press(single)
        val plain = StringBuilder()
        fun send() { if (plain.isNotEmpty()) { forget(); text(plain.toString()); plain.clear() } }
        for (c in typed.replace("\r\n", "\n")) when (c) {
            '\n', '\r' -> { send(); press(KeyNames.ENTER) }
            '\t' -> { send(); press(KeyNames.TAB) }
            else -> plain.append(c)
        }
        send()
    }

    /** A key event of Android. False for keys that stay on this device: back, volume and what has no name. */
    fun event(scanCode: Int, keyCode: Int, down: Boolean, character: Int): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK) return false
        KeyNames.ofScanCode(scanCode)?.let { name ->
            // Modifiers of the row also count for a key of a real keyboard
            if (down && waiting.isNotEmpty() && !isModifier(name)) press(name) else key(name, down)
            return true
        }
        // On-screen keyboards give no scan code
        val name = SOFT[keyCode]
        if (name == null && character == 0) return false
        if (down) if (name != null) press(name) else type(String(Character.toChars(character)))
        return true
    }

    private fun isModifier(name: String) = listOf("Control", "Alt", "Shift", "Meta").any { name == it + "Left" || name == it + "Right" }

    private companion object {
        val SOFT = mapOf(
            KeyEvent.KEYCODE_ENTER to KeyNames.ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER to KeyNames.ENTER, KeyEvent.KEYCODE_DEL to KeyNames.BACKSPACE,
            KeyEvent.KEYCODE_FORWARD_DEL to KeyNames.DELETE, KeyEvent.KEYCODE_TAB to KeyNames.TAB, KeyEvent.KEYCODE_ESCAPE to KeyNames.ESCAPE,
            KeyEvent.KEYCODE_DPAD_UP to KeyNames.UP, KeyEvent.KEYCODE_DPAD_DOWN to KeyNames.DOWN, KeyEvent.KEYCODE_DPAD_LEFT to KeyNames.LEFT,
            KeyEvent.KEYCODE_DPAD_RIGHT to KeyNames.RIGHT, KeyEvent.KEYCODE_MOVE_HOME to KeyNames.HOME, KeyEvent.KEYCODE_MOVE_END to KeyNames.END,
            KeyEvent.KEYCODE_PAGE_UP to KeyNames.PAGE_UP, KeyEvent.KEYCODE_PAGE_DOWN to KeyNames.PAGE_DOWN,
        )
    }
}

/** The key that gives [c] on a US keyboard: only for shortcuts, where the text itself would do nothing. */
fun keyOf(c: Char): String? = when (c) {
    in 'a'..'z' -> "Key${c.uppercaseChar()}"
    in 'A'..'Z' -> "Key$c"
    in '0'..'9' -> "Digit$c"
    else -> mapOf(' ' to "Space", '-' to "Minus", '=' to "Equal", '+' to "Equal", '[' to "BracketLeft", ']' to "BracketRight", ';' to "Semicolon", '\'' to "Quote",
        '`' to "Backquote", '\\' to "Backslash", ',' to "Comma", '.' to "Period", '/' to "Slash", '\n' to "Enter", '\t' to "Tab")[c]
}
