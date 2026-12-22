package org.novrin.remote.ui

import android.os.SystemClock
import android.text.InputType
import android.view.KeyCharacterMap
import android.view.KeyEvent as AndroidKey
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyInputModifierNode
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.platform.InspectorInfo
import androidx.compose.ui.platform.PlatformTextInputMethodRequest
import androidx.compose.ui.platform.PlatformTextInputModifierNode
import androidx.compose.ui.platform.establishTextInputSession
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.KeyNames
import org.novrin.remote.core.Say
import org.novrin.remote.ui.look.*

/**
 * Keys and text on their way to the computer, in order. A host drops what comes faster than 500 messages a second, so
 * a long text waits here. What can no longer be sent is not lost silently: then [lost] is called. Only for the main thread.
 */
@Stable
class Typing(private val key: (name: String, down: Boolean) -> Unit, private val text: (String) -> Unit, private val lost: () -> Unit) {
    companion object {
        /** At most so many messages in [PAUSE_MS]; that leaves room for the pointer. */
        const val MANY = 30
        const val PAUSE_MS = 100L
    }

    private class Message(val isText: Boolean, val send: () -> Unit)
    private val queue = ArrayDeque<Message>()
    private val more = Channel<Unit>(Channel.CONFLATED)

    val keys = Keys({ name, down -> put(Message(false) { key(name, down) }) }, ::pieces)
    /** Whether the computer takes input now. */
    var mayControl = false
        set(may) { field = may; if (!may) reset() }

    /** Nothing waits any more: no modifier and nothing on its way. */
    fun reset() {
        keys.forget()
        if (queue.any { it.isText }) lost()
        queue.clear()
    }

    /** The line has ended: then a key that waits is missed as well. */
    fun cutOff() {
        if (queue.isNotEmpty()) lost()
        queue.clear()
        reset()
    }

    private fun put(message: Message) {
        if (!mayControl) { if (message.isText) lost(); return }
        queue += message
        more.trySend(Unit)
    }

    private fun pieces(typed: String) {
        var from = 0
        while (from < typed.length) {
            val to = typed.offsetByCodePoints(from, minOf(Say.MAX_TEXT, typed.codePointCount(from, typed.length)))
            val piece = typed.substring(from, to)
            put(Message(true) { text(piece) })
            from = to
        }
    }

    /** Sends until it is cancelled. */
    suspend fun run() {
        var since = 0L
        var sent = 0
        while (true) {
            val next = queue.removeFirstOrNull()
            if (next == null) { more.receive(); continue }
            if (SystemClock.uptimeMillis() - since >= PAUSE_MS) { since = SystemClock.uptimeMillis(); sent = 0 }
            next.send()
            if (++sent == MANY) { delay(PAUSE_MS); since = SystemClock.uptimeMillis(); sent = 0 }
        }
    }

    /** Sends the word that an on-screen keyboard still works on; it must stand before the next key. */
    internal var finishWord: () -> Unit = {}
    fun press(name: String) { finishWord(); keys.press(name) }
    fun toggle(modifier: String) { finishWord(); keys.toggle(modifier) }

    /** False for what stays on this device. */
    internal fun event(e: AndroidKey): Boolean {
        if (!mayControl || e.action != AndroidKey.ACTION_DOWN && e.action != AndroidKey.ACTION_UP) return false
        if (e.action == AndroidKey.ACTION_DOWN) finishWord()
        return keys.event(e.scanCode, e.keyCode, e.action == AndroidKey.ACTION_DOWN, e.unicodeChar and KeyCharacterMap.COMBINING_ACCENT_MASK)
    }
}

/** While something in here has the focus, a real keyboard types on the computer; so does the on-screen one while [soft]. */
internal fun Modifier.typesOn(typing: Typing, soft: Boolean) = this then TypingElement(typing, soft)

private data class TypingElement(val typing: Typing, val soft: Boolean) : ModifierNodeElement<TypingNode>() {
    override fun create() = TypingNode(typing, soft)
    override fun update(node: TypingNode) = node.now(typing, soft)
    override fun InspectorInfo.inspectableProperties() { name = "typesOn" }
}

private class TypingNode(private var typing: Typing, private var soft: Boolean) : Modifier.Node(), PlatformTextInputModifierNode, KeyInputModifierNode {
    private var open: Job? = null

    fun now(typing: Typing, soft: Boolean) {
        if (typing === this.typing && soft == this.soft) return
        this.typing = typing
        this.soft = soft
        begin()
    }

    override fun onAttach() = begin()

    private fun begin() {
        open?.cancel()
        val typing = typing
        open = if (soft) coroutineScope.launch {
            establishTextInputSession {
                // At its end Compose finishes the word that is still worked on
                startInputMethod(PlatformTextInputMethodRequest { about ->
                    about.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
                    about.imeOptions = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_ENTER_ACTION or EditorInfo.IME_FLAG_NO_FULLSCREEN or
                        EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
                    about.initialSelStart = 0
                    about.initialSelEnd = 0
                    TypingConnection(view, typing)
                })
            }
        } else null
    }

    override fun onPreKeyEvent(event: KeyEvent) = typing.event(event.nativeKeyEvent)
    override fun onKeyEvent(event: KeyEvent) = false
}

/** What an on-screen keyboard says. Nothing is kept here but the word that it still works on. */
private class TypingConnection(view: View, private val typing: Typing) : BaseInputConnection(view, false) {
    private var word = ""

    init {
        typing.finishWord = {
            if (word.isNotEmpty()) {
                finishComposingText()
                // Or the keyboard would send the same word once more
                view.context.getSystemService(InputMethodManager::class.java)?.restartInput(view)
            }
        }
    }

    override fun setComposingText(text: CharSequence, newCursorPosition: Int): Boolean { word = text.toString(); return true }
    /** What was sent cannot be worked on again. */
    override fun setComposingRegion(start: Int, end: Int) = true
    override fun commitText(text: CharSequence, newCursorPosition: Int): Boolean { word = ""; typing.keys.type(text.toString()); return true }
    override fun finishComposingText(): Boolean { val text = word; word = ""; if (text.isNotEmpty()) typing.keys.type(text); return true }

    override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
        repeat(beforeLength.coerceAtMost(MOST)) { typing.keys.press(KeyNames.BACKSPACE) }
        repeat(afterLength.coerceAtMost(MOST)) { typing.keys.press(KeyNames.DELETE) }
        return true
    }
    override fun deleteSurroundingTextInCodePoints(beforeLength: Int, afterLength: Int) = deleteSurroundingText(beforeLength, afterLength)
    override fun performEditorAction(actionCode: Int): Boolean { finishComposingText(); typing.keys.press(KeyNames.ENTER); return true }
    override fun sendKeyEvent(event: AndroidKey): Boolean {
        if (event.action == AndroidKey.ACTION_DOWN) finishComposingText()
        return typing.event(event) || super.sendKeyEvent(event)
    }

    /** Some keyboards ask to delete "everything" with a huge number. */
    private companion object { const val MOST = 100 }
}

/** Keys that an on-screen keyboard does not have. */
@Composable
fun KeyRow(typing: Typing, system: HostSystem, enabled: Boolean, modifier: Modifier = Modifier) =
    Row(modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), Arrangement.spacedBy(6.dp)) {
        @Composable fun one(label: String, name: String, spoken: String = label) = KeyButton(label, spoken, enabled, null) { typing.press(name) }
        @Composable fun waits(label: String, name: String) = KeyButton(label, label, enabled, name in typing.keys.waiting) { typing.toggle(name) }
        one("Esc", KeyNames.ESCAPE, "Escape")
        one("Tab", KeyNames.TAB)
        waits("Ctrl", KeyNames.CONTROL)
        waits("Alt", KeyNames.ALT)
        waits("Shift", KeyNames.SHIFT)
        waits(if (system == HostSystem.Mac) "Cmd" else "Win", KeyNames.META)
        one("\u2190", KeyNames.LEFT, "Arrow left")
        one("\u2191", KeyNames.UP, "Arrow up")
        one("\u2193", KeyNames.DOWN, "Arrow down")
        one("\u2192", KeyNames.RIGHT, "Arrow right")
        one("Del", KeyNames.DELETE, "Delete")
        one("Home", KeyNames.HOME)
        one("End", KeyNames.END)
        one("PgUp", KeyNames.PAGE_UP, "Page up")
        one("PgDn", KeyNames.PAGE_DOWN, "Page down")
        for (n in 1..12) one("F$n", "F$n")
    }

/** [waiting] is null for a key that is no modifier. */
@Composable
private fun KeyButton(label: String, spoken: String, enabled: Boolean, waiting: Boolean?, press: () -> Unit) {
    val shape = RoundedCornerShape(NovrinRadii.Button)
    val on = waiting == true
    Box(
        Modifier.heightIn(min = 48.dp).widthIn(min = 48.dp).clip(shape)
            .background(if (on) NovrinColors.Brand else NovrinColors.IconButton, shape).border(if (on) 2.dp else 1.dp, if (on) NovrinColors.Focus else NovrinColors.SheetBorder, shape)
            .then(if (waiting == null) Modifier.clickable(enabled, role = Role.Button, onClick = press) else Modifier.toggleable(waiting, enabled, Role.Switch) { press() })
            .semantics { contentDescription = spoken; if (on) stateDescription = "Waits for the next key" }.padding(horizontal = 12.dp, vertical = 10.dp),
        Alignment.Center,
    ) { Text(label, color = if (enabled) NovrinColors.Text else NovrinColors.Text3, style = NovrinType.Button) }
}

/** The part of the bar that types. */
@Composable
fun TypingPart(typing: Typing, system: HostSystem, enabled: Boolean, soft: Boolean, setSoft: (Boolean) -> Unit) {
    Chip(if (soft) "Hide keyboard" else "Keyboard", { setSoft(!soft) }, enabled = enabled)
    KeyRow(typing, system, enabled)
}
