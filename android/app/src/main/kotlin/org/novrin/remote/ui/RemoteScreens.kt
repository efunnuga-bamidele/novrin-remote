package org.novrin.remote.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.Problem
import org.novrin.remote.data.Computer
import org.novrin.remote.model.*
import org.novrin.remote.ui.look.*

/** What the screens ask of the model. Those that suspend may throw a [Problem]. */
class RemoteActions(
    /** Only after Pair was pressed; [ask] shows a question first. */
    val pair: (address: String, code: String) -> Unit = { _, _ -> },
    val pairLink: (String) -> Unit = {},
    val ask: (String) -> Unit = {},
    val yes: (Asked) -> Unit = {},
    val askedIsDone: (Asked) -> Unit = {},
    val failureIsRead: () -> Unit = {},
    val pairedIsRead: () -> Unit = {},
    val troubleIsRead: () -> Unit = {},
    val rename: suspend (id: String, name: String) -> Unit = { _, _ -> },
    val forget: suspend (String) -> Unit = {},
    val remember: suspend (helper: String, id: String) -> WakeStep = { _, _ -> WakeStep("", WakeStep.Outcome.Done) },
    val wake: (String) -> Unit = {},
    val stopWaking: (String) -> Unit = {},
    val closeWake: (String) -> Unit = {},
    val changeAddress: suspend (id: String, typed: String) -> Unit = { _, _ -> },
    /** Looks at the computers until it is cancelled. */
    val watch: suspend () -> Unit = {},
) {
    constructor(m: RemoteModel) : this(
        m::pair, m::pairLink, m::ask, m::yes, m::askedIsDone, m::failureIsRead, m::pairedIsRead, m::troubleIsRead,
        m::rename, m::forget, m::remember, m::wake, m::stopWaking, m::closeWake, m::changeAddress, m::watch,
    )
}

/** The name of this phone as other computers see it, and the version of the app. */
data class About(val phone: String, val version: String)

/** The whole app. */
@Composable
fun RemoteScreens(state: RemoteState, actions: RemoteActions, about: About, start: Nav = Nav()) {
    var nav by rememberSaveable(stateSaver = Nav.Saver) { mutableStateOf(start) }
    val go = { n: Nav -> actions.failureIsRead(); nav = n }
    val home = { go(Nav()) }
    val all = state.computers
    val chosen = all?.find { it.id == nav.id }
    // A computer that is gone has no pages
    val page = if (all != null && nav.id != null && chosen == null) Page.Computers else nav.page
    BackHandler(page != Page.Computers) { home() }
    LaunchedEffect(state.paired) { if (state.paired != null && nav.page != Page.Session) nav = Nav() }

    var asking by remember { mutableStateOf<CardQuestion?>(null) }
    // One question at a time: a link waits for the question that is open, and for a pairing that goes on
    val open = asking
    val link = state.links.firstOrNull()
    if (open != null) key(open) { CardQuestionWindow(open, actions) { asking = null } }
    else if (link != null && state.pairing?.let { it.isGoing && !it.fromLink } != true) LinkQuestion(link, state.pairing, actions)

    if (page == Page.Session) { SessionPage(nav.id!!, chosen, state.wakes[nav.id], actions, home); return }
    when (page) {
        Page.Settings -> NovrinScaffoldWithTitle("Settings", home) { SettingsPage(about) }
        Page.Add, Page.PairAgain -> NovrinScaffoldWithTitle(if (page == Page.Add) "Add a computer" else "Pair again", home) {
            Box(Modifier.imePadding()) { Scroll { Pane {
                if (chosen != null) Text(chosen.name, style = NovrinType.TileValue)
                Note("On the other computer, open Novrin Remote, choose This Computer, turn it on and press Show a Code.", Modifier.padding(bottom = 8.dp))
                key(page, nav.id) { PairForm(chosen?.address?.label.orEmpty(), state.pairing, actions) }
            } } }
        }
        else -> NovrinScaffoldWithTitle(if (all.isNullOrEmpty()) "Novrin Remote" else "My computers", settings = { go(Nav(Page.Settings)) }) {
            WhileSeen(actions.watch)
            Box(Modifier.imePadding()) {
                if (all != null) BoxWithConstraints {
                    val two = hasTwoColumns(maxWidth.value, LocalDensity.current.fontScale)
                    Scroll(if (two && all.isNotEmpty()) 1240.dp else 920.dp) {
                        News(state, actions, all.isEmpty())
                        if (all.isEmpty()) Intro(state, actions)
                        else {
                            all.chunked(if (two) 2 else 1).forEach { row ->
                                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    row.forEach { c -> key(c.id) { Box(Modifier.weight(1f)) { ComputerCard(c, all, state.reach[c.id], state.wakes[c.id], actions, go) { asking = it } } } }
                                    if (two && row.size == 1) Spacer(Modifier.weight(1f))
                                }
                            }
                            Chip("Add a computer", { go(Nav(Page.Add)) })
                        }
                    }
                }
            }
        }
    }
}

/** Runs [work] while this is on the screen, and not while the app is in the background. */
@Composable
private fun WhileSeen(work: suspend () -> Unit) {
    val life = LocalLifecycleOwner.current
    val newest by rememberUpdatedState(work)
    LaunchedEffect(life) { life.repeatOnLifecycle(Lifecycle.State.STARTED) { newest() } }
}

@Composable
internal fun NovrinScaffoldWithTitle(title: String, back: (() -> Unit)? = null, settings: (() -> Unit)? = null, content: @Composable () -> Unit) = NovrinScaffold {
    Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = 8.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
        if (back != null) SymbolButton(Glyph.Chevron, "Back", back, turned = true) else Spacer(Modifier.width(4.dp))
        Text(title, Modifier.weight(1f).semantics { heading() }, style = NovrinType.SheetTitle)
        if (settings != null) SymbolButton(Glyph.Gear, "Settings", settings)
    }
    content()
}

/** What happened while people looked elsewhere. The form tells about its own pairing itself. */
@Composable
private fun News(state: RemoteState, actions: RemoteActions, hasForm: Boolean) {
    state.trouble?.let { NewsPane("Something on this phone", it, actions.troubleIsRead) }
    state.paired?.let { NewsPane("Paired with ${it.name}", if (it.system == HostSystem.Waker) "To let it wake a computer, choose that on the card of the computer." else "Press Connect to see it.", actions.pairedIsRead) }
    val p = state.pairing?.takeIf { !it.fromLink && !hasForm } ?: return
    if (p.isGoing) Pane { Note("Pairing with ${p.label}: asking the computer", Modifier.semantics { liveRegion = LiveRegionMode.Polite }) }
    else NewsPane("Pairing with ${p.label} did not work", p.problem!!, actions.failureIsRead)
}

@Composable
private fun NewsPane(title: String, words: String, read: () -> Unit) = Pane {
    Column(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) { Text(title, style = NovrinType.TileValue); Note(words) }
    Chip("OK", read)
}

@Composable
private fun Intro(state: RemoteState, actions: RemoteActions) {
    Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), Arrangement.spacedBy(10.dp)) {
        Emblem(MiniEmblem.Computer, size = 72.dp)
        Text("See, control and wake your own computers.", style = NovrinType.HeroTitle)
        Note("On the other computer, open Novrin Remote and turn it on. Press Show a Code there, then type its address and the code here.")
    }
    Pane { PairForm("", state.pairing, actions) }
}

private val HostSystem.words get() = when (this) {
    HostSystem.Mac -> "Mac"; HostSystem.Windows -> "Windows"; HostSystem.Linux -> "Linux"; HostSystem.Waker -> "Waker: wakes your other computers"; HostSystem.Unknown -> "Computer"
}

private class CardState(val words: String, val glyph: Glyph, val colour: Color, val why: String? = null)

/** What is known, and no more: from here, asleep, off and "not turned on in Novrin Remote" look the same. */
private fun state(c: Computer, reach: Reach?): CardState {
    // A look at an address that it no longer has says nothing
    val seen = reach?.takeIf { it.address == c.address } ?: return CardState("Looking", Glyph.Refresh, NovrinColors.Unknown)
    val problem = seen.problem ?: return CardState("Ready", Glyph.Check, NovrinColors.Ok)
    return if (problem == Problem.NotReached && c.system != HostSystem.Waker && c.mac.isNotEmpty()) CardState(
        "Asleep or off", Glyph.Unknown, NovrinColors.Unknown,
        "It does not answer. If it is on, look whether Novrin Remote is turned on there, and whether this device is in the same network or in your VPN.",
    )
    else CardState("Not reached", Glyph.Warning, NovrinColors.Attention, problem.words)
}

@Composable
private fun ComputerCard(c: Computer, all: List<Computer>, reach: Reach?, wake: Waked?, actions: RemoteActions, go: (Nav) -> Unit, ask: (CardQuestion) -> Unit) = Pane {
    val isWaker = c.system == HostSystem.Waker
    val state = if (c.forgotUs) null else state(c, reach)
    Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Emblem(if (isWaker) MiniEmblem.Waker else MiniEmblem.Computer, size = 40.dp.withLetters)
        Column(Modifier.weight(1f)) {
            Text(c.name, Modifier.semantics { heading() }, style = NovrinType.TileValue)
            Note(c.system.words)
            Note(c.address.label)
            if (state != null) Row(Modifier.padding(top = 4.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                GlyphIcon(state.glyph, size = 18.dp.withLetters, color = state.colour)
                Text(state.words, style = NovrinType.BodyStrong)
            }
        }
    }
    state?.why?.let { Note(it) }
    if (c.forgotUs) Trouble(Problem.Unauthorized.words, Modifier.padding(vertical = 4.dp))
    Chips {
        if (c.forgotUs) CardChip("Pair again", "Pair again with ${c.name}") { go(Nav(Page.PairAgain, c.id)) }
        else if (!isWaker) {
            CardChip("Connect", "Connect to ${c.name}") { go(Nav(Page.Session, c.id)) }
            CardChip("Wake", "Wake ${c.name}", wake?.isGoing != true) { actions.wake(c.id) }
            // Which computers a waker already knows, it does not tell
            if (c.mac.isNotEmpty()) all.filter { it.system == HostSystem.Waker && !it.forgotUs }.forEach { w ->
                CardChip("Let ${w.name} wake it", "Let ${w.name} wake ${c.name}") { ask(CardQuestion.Remember(w, c)) }
            }
        }
        CardChip("Rename", "Rename ${c.name}") { ask(CardQuestion.Rename(c)) }
        CardChip("Change address", "Change the address of ${c.name}") { ask(CardQuestion.ChangeAddress(c)) }
        CardChip("Forget", "Forget ${c.name}") { ask(CardQuestion.Forget(c)) }
    }
    if (wake != null) WakeSteps(c, wake, actions)
}

@Composable
private fun Chips(content: @Composable () -> Unit) =
    FlowRow(Modifier.padding(top = 6.dp), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) { content() }

/** [label] is read aloud: it also names the computer. */
@Composable
private fun CardChip(text: String, label: String, enabled: Boolean = true, onClick: () -> Unit) = Chip(text, onClick, Modifier.semantics { contentDescription = label }, enabled)

@Composable
internal fun WakeSteps(c: Computer, wake: Waked, actions: RemoteActions) = Column(Modifier.padding(top = 10.dp).semantics { liveRegion = LiveRegionMode.Polite }, Arrangement.spacedBy(8.dp)) {
    wake.state.steps.filter { !wake.stopped || it.outcome != WakeStep.Outcome.Doing }.forEach { s ->
        Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(10.dp)) {
            val (glyph, colour, said) = when (s.outcome) {
                WakeStep.Outcome.Doing -> Triple(Glyph.Refresh, NovrinColors.Unknown, "Going on")
                WakeStep.Outcome.Done -> Triple(Glyph.Check, NovrinColors.Ok, "Done")
                WakeStep.Outcome.Failed -> Triple(Glyph.Warning, NovrinColors.Attention, "Failed")
            }
            GlyphIcon(glyph, Modifier.padding(top = 1.dp).semantics { contentDescription = said }, 18.dp.withLetters, colour)
            Note(s.words)
        }
    }
    when (val end = wake.state.end) {
        is WakeState.End.Failed -> Trouble(end.words)
        WakeState.End.Awake -> Text("${c.name} is awake.", style = NovrinType.BodyStrong)
        null -> Note(if (wake.stopped) "Stopped." else "Waiting for ${c.name} to answer. This can take 90 seconds.")
    }
    if (wake.isGoing) CardChip("Stop", "Stop waking ${c.name}") { actions.stopWaking(c.id) } else CardChip("Close", "Close the steps of ${c.name}") { actions.closeWake(c.id) }
}

@Composable
private fun SettingsPage(about: About) = Scroll {
    Pane(title = "This phone") {
        Text(about.phone, style = NovrinType.TileValue)
        Note("Computers that you pair see this name. It is the name of the phone in the settings of Android; a computer keeps the one it saw when you paired.")
    }
    Pane(title = "What is kept") {
        Note("For each computer: its name, address, system and hardware address, the fingerprint of its certificate, and a key, which is encrypted.")
        Note("Pairing codes and pictures are not kept. Nothing is part of a backup, and the app talks only to your own computers.")
        Note("Forget removes all of it for that computer.")
    }
    Pane(title = "Version") { Text("Novrin Remote ${about.version}", style = NovrinType.TileValue) }
}
