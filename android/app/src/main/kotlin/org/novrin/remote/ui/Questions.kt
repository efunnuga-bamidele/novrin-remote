package org.novrin.remote.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.launch
import org.novrin.remote.core.Problem
import org.novrin.remote.data.Computer
import org.novrin.remote.model.Asked
import org.novrin.remote.model.Pairing
import org.novrin.remote.model.WakeStep
import org.novrin.remote.ui.look.*

/** Something that went wrong, read aloud when it appears. */
@Composable
fun Trouble(words: String, modifier: Modifier = Modifier) = Row(modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }, Arrangement.spacedBy(10.dp)) {
    GlyphIcon(Glyph.Critical, Modifier.padding(top = 1.dp), 18.dp.withLetters, NovrinColors.Bad)
    Text(words, style = NovrinType.BodyStrong)
}

/** Work that people started: one at a time, with what went wrong. */
@Stable
class Work(private val scope: kotlinx.coroutines.CoroutineScope) {
    var isBusy by mutableStateOf(false)
        private set
    var problem by mutableStateOf<String?>(null)
        private set

    fun start(work: suspend () -> Unit) {
        if (isBusy) return
        isBusy = true
        problem = null
        scope.launch { try { work() } catch (p: Problem) { problem = p.words } finally { isBusy = false } }
    }
}

@Composable
fun rememberWork(vararg keys: Any?): Work { val scope = rememberCoroutineScope(); return remember(*keys) { Work(scope) } }

/** The window of a question. It takes no touches beside it: only its buttons and the back key answer. */
@Composable
private fun QuestionWindow(title: String, text: String, close: () -> Unit, mayClose: Boolean = true, content: @Composable ColumnScope.() -> Unit) =
    Dialog({ if (mayClose) close() }, DialogProperties(dismissOnClickOutside = false, usePlatformDefaultWidth = false)) {
        val shape = RoundedCornerShape(20.dp)
        Column(
            Modifier.padding(20.dp).widthIn(max = 440.dp).fillMaxWidth().clip(shape).background(NovrinBrushes.Sheet, shape).border(1.dp, NovrinColors.SheetBorder, shape)
                .verticalScroll(rememberScrollState()).padding(22.dp),
            Arrangement.spacedBy(14.dp),
        ) {
            Text(title, Modifier.semantics { heading() }, style = NovrinType.HeroTitle)
            Note(text)
            content()
        }
    }

/** Asks before [act]. It stays open while [act] works and when that fails, and says why; [act] closes it. */
@Composable
fun Question(title: String, text: String, yes: String, busy: String, close: () -> Unit, act: suspend () -> Unit, content: @Composable (isBusy: Boolean) -> Unit = {}) {
    val work = rememberWork()
    QuestionWindow(title, text, close, !work.isBusy) {
        content(work.isBusy)
        work.problem?.let { Trouble(it) }
        if (work.isBusy) Note(busy, Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Chip("Cancel", close, enabled = !work.isBusy)
            Chip(yes, { work.start(act) }, enabled = !work.isBusy)
        }
    }
}

/** What people chose on the card of a computer, and must still say yes to. */
sealed interface CardQuestion {
    data class Rename(val computer: Computer) : CardQuestion
    data class ChangeAddress(val computer: Computer) : CardQuestion
    data class Forget(val computer: Computer) : CardQuestion
    data class Remember(val helper: Computer, val computer: Computer) : CardQuestion
}

@Composable
fun CardQuestionWindow(question: CardQuestion, actions: RemoteActions, close: () -> Unit) = when (question) {
    is CardQuestion.Rename -> {
        val c = question.computer
        var name by rememberSaveable { mutableStateOf(c.name) }
        Question("Rename ${c.name}", "Only this phone uses the name. Leave it empty for the computer's own name.", "Rename", "Saving", close, { actions.rename(c.id, name); close() }) { isBusy ->
            Field("Name", c.hostName ?: c.address.label, name, { name = it }, isBusy, KeyboardOptions(imeAction = ImeAction.Done)) {}
        }
    }
    is CardQuestion.ChangeAddress -> {
        val c = question.computer
        var address by rememberSaveable { mutableStateOf(c.address.label) }
        Question(
            "Change the address of ${c.name}", "Only for the same computer under a new address. Its key and its name stay. Another computer there is refused, because its certificate differs: add that one instead.",
            "Change", "Saving", close, { actions.changeAddress(c.id, address); close() },
        ) { isBusy ->
            Field("Address", "192.168.1.10", address, { address = it }, isBusy, KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done)) {}
        }
    }
    is CardQuestion.Forget -> {
        val c = question.computer
        Question(
            "Forget ${c.name}?", "Its key is removed from this phone. To see it again, you pair again. On ${c.name} itself, this phone stays in the list until you remove it there.",
            "Forget", "Removing its key", close, { actions.forget(c.id); close() },
        )
    }
    is CardQuestion.Remember -> {
        val (helper, c) = question
        var answer by remember { mutableStateOf<WakeStep?>(null) }
        when (val a = answer) {
            null -> Question(
                "Let ${helper.name} wake ${c.name}?", "${helper.name} keeps the name and the hardware address of ${c.name}, and sends the wake-up signal when one of your paired devices asks.",
                "Allow", "Asking ${helper.name}", close, { answer = actions.remember(helper.id, c.id) },
            )
            else -> QuestionWindow(if (a.outcome == WakeStep.Outcome.Done) "Done" else "This did not work", a.words, close) { Chip("Close", close) }
        }
    }
}

/**
 * A link wants this phone to pair. Any web page can open one, so nothing is asked of any computer before a yes. The
 * pairing itself is the model's: it goes on without this window, and the model takes the question back at its end.
 */
@Composable
fun LinkQuestion(asked: Asked, pairing: Pairing?, actions: RemoteActions) = key(asked) {
    val link = asked.link
    val close = { actions.askedIsDone(asked) }
    if (link == null) QuestionWindow("This pairing link is not complete", "Copy the whole link from the other computer, or type its address and the code.", close) { Chip("Close", close) }
    else {
        val mine = pairing?.takeIf { it.fromLink }
        val isBusy = mine?.isGoing == true
        QuestionWindow(
            "Pair with the computer at ${link.address.label}?", "A link or a QR code asked for this. Go on only if you made it on your own computer just now.", close, !isBusy,
        ) {
            mine?.problem?.let { Trouble(it) }
            if (isBusy) Note("Asking the computer", Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Chip("Cancel", close, enabled = !isBusy)
                Chip("Pair", { actions.yes(asked) }, enabled = !isBusy)
            }
        }
    }
}
