package org.novrin.remote.ui

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MenuDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import org.novrin.remote.core.HostAction
import org.novrin.remote.core.Right
import org.novrin.remote.model.Session
import org.novrin.remote.model.SessionState
import org.novrin.remote.ui.look.*

/** The part of the bar for what is needed less often: which screen, the clipboard, Lock and Sleep. Nothing when none of it is there. */
@Composable
fun MorePart(state: SessionState, name: String, session: Session) {
    val phone = rememberPhoneClipboard()
    var isOpen by remember { mutableStateOf(false) }
    var asking by rememberSaveable { mutableStateOf<HostAction?>(null) }
    val hasControl = Right.Control in state.rights
    val hasClipboard = Right.Clipboard in state.rights
    if (state.screens.size > 1 || hasClipboard || hasControl) Box {
        val choose = { what: () -> Unit -> isOpen = false; what() }
        Chip("More", { isOpen = true })
        DropdownMenu(
            isOpen, { isOpen = false }, Modifier.widthIn(min = 200.dp), shape = RoundedCornerShape(NovrinRadii.Button),
            containerColor = NovrinColors.Base1, border = BorderStroke(1.dp, NovrinColors.SheetBorder),
        ) {
            if (state.screens.size > 1) {
                Note("Screens", Modifier.padding(horizontal = 12.dp, vertical = 6.dp).semantics { heading() })
                for (screen in state.screens) {
                    val isSeen = screen.id == state.view.screen
                    Item("${screen.name}, ${screen.width}\u00A0×\u00A0${screen.height}", true, Modifier.semantics { selected = isSeen }, isSeen) { choose { session.look(screen = screen.id) } }
                }
            }
            if (hasClipboard) {
                Item("Send clipboard", state.mayUseClipboard) {
                    choose { phone.text()?.let(session::sendClipboard) ?: session.tell("There is no text in the clipboard of this phone.") }
                }
                Item("Get clipboard", state.mayUseClipboard) { choose { session.getClipboard() } }
            }
            if (hasControl) {
                Item("Lock", state.mayControl) { choose { asking = HostAction.Lock } }
                Item("Sleep", state.mayControl) { choose { asking = HostAction.Sleep } }
            }
        }
    }
    // A yes that cannot reach the computer is worse than no question
    LaunchedEffect(state.mayControl) { if (!state.mayControl) asking = null }
    val close = { asking = null }
    when (asking) {
        HostAction.Lock -> Question("Lock $name?", "Its screen is not shown here until somebody unlocks it there. This app cannot unlock it.", "Lock", "Locking", close, { session.action(HostAction.Lock); close() })
        HostAction.Sleep -> Question("Put $name to sleep?", "The connection ends, and whatever runs on it stops until it wakes up. Waking it from here works only if it is set up for that.", "Sleep", "Going to sleep", close, { session.action(HostAction.Sleep); close() })
        null -> Unit
    }
}

@Composable
private fun Item(text: String, enabled: Boolean, modifier: Modifier = Modifier, isChosen: Boolean = false, onClick: () -> Unit) = DropdownMenuItem(
    { Text(text, style = NovrinType.Button) }, onClick, modifier, enabled = enabled,
    trailingIcon = if (isChosen) { { GlyphIcon(Glyph.Check, Modifier, 18.dp.withLetters, NovrinColors.Text) } } else null,
    colors = MenuDefaults.itemColors(textColor = NovrinColors.Text, disabledTextColor = NovrinColors.Text3),
)

/** Takes what comes from the clipboard of the computer. Text that nobody asked for gets to the phone only after a yes. */
@Composable
fun ClipboardPart(session: Session, holder: SessionHolder, name: String) {
    val phone = rememberPhoneClipboard()
    val keep = { text: String ->
        session.tell(if (phone.keep(text)) "The clipboard of $name is on this phone now." else "The clipboard of $name is too long for this phone.")
    }
    LaunchedEffect(session) {
        session.clipboard.collect { clip ->
            when {
                clip.text.isEmpty() -> session.tell("There is no text in the clipboard of $name.")
                clip.asked -> keep(clip.text)
                else -> holder.offer(clip)
            }
        }
    }
    val offered = holder.offered.collectAsState().value ?: return
    // A yes counts only for the text whose question was on the screen
    key(offered) {
        val length = offered.text.run { codePointCount(0, length) }
        Question(
            "Take the clipboard of $name?", "$name sent text that you did not ask for just now: ${if (length == 1) "1 character" else "$length characters"}. It would replace the clipboard of this phone.",
            "Take it", "Taking it", holder::answered, { keep(offered.text); holder.answered() },
        )
    }
}

@Composable
private fun rememberPhoneClipboard(): PhoneClipboard { val context = LocalContext.current; return remember(context) { PhoneClipboard(context) } }

/** The clipboard of the phone, only as plain text. Nothing of it is ever logged or written down. */
private class PhoneClipboard(context: Context) {
    private val manager = context.getSystemService(ClipboardManager::class.java)

    /** Null when there is no text. Files and pictures are not opened. */
    fun text(): String? = manager.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString()?.ifEmpty { null }

    /**
     * False when Android does not take it: it hands on no more than about 1 MB, and a computer may send that much.
     * It may be a password, so Android, which shows what is copied from 13 on, is told not to.
     */
    fun keep(text: String): Boolean {
        val clip = ClipData.newPlainText("Novrin Remote", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
        return try { manager.setPrimaryClip(clip); true } catch (_: RuntimeException) { false }
    }
}
