package org.novrin.remote.model

import android.os.SystemClock
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import org.novrin.remote.core.Frames
import org.novrin.remote.core.FromHost
import org.novrin.remote.core.HostAction
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Picture
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Right
import org.novrin.remote.core.Say
import org.novrin.remote.core.Screen
import org.novrin.remote.data.Computers
import org.novrin.remote.net.Clock
import org.novrin.remote.net.Line
import org.novrin.remote.net.Opened
import org.novrin.remote.net.within

sealed interface Phase {
    data object Connecting : Phase
    data object Open : Phase
    /** The line was lost and is being made again; the last picture stays. */
    data object Again : Phase
    /** Another device is connected: ask, then [Session.takeOver] or [Session.bye]. */
    data object Busy : Phase
    /** For good; a new try is a new [Session]. No [words] when the person ended it here. */
    data class Ended(val words: String?) : Phase
}

/** What is asked of the host. No [screen] while none is known. */
data class View(val screen: String?, val maxSide: Int, val quality: Int = 60, val fps: Int = 15)

data class SessionState(
    val phase: Phase = Phase.Connecting,
    val hostName: String? = null,
    val screens: List<Screen> = emptyList(),
    val view: View,
    val rights: Set<Right> = emptySet(),
    /** The computer is locked: no pictures come. */
    val locked: Boolean = false,
    /** The app is in the background. */
    val paused: Boolean = false,
    /** False while the computer itself does not let the app control it. */
    val input: Boolean = true,
    /** The computer does not let the app see its screen. */
    val screenForbidden: Boolean = false,
    /** Something that went wrong, until [Session.noticed]. */
    val notice: String? = null,
    /** Text or keys may not have got to the computer; no more of them go there until [Session.textRead]. */
    val textLost: Boolean = false,
    /** Something that people should know and that is no trouble, until [Session.noticed]. */
    val news: String? = null,
) {
    val mayControl get() = phase == Phase.Open && Right.Control in rights && input && !locked && !paused
    val mayType get() = mayControl && !textLost
    val mayUseClipboard get() = phase == Phase.Open && Right.Clipboard in rights

    /** Why something is missing, as long as it is. */
    val hint: String? get() = when {
        phase != Phase.Open -> null
        locked -> "The computer is locked. Its screen comes back when somebody unlocks it there."
        Right.See !in rights -> "This device may not see the screen of this computer. Allow it there in the settings."
        screenForbidden -> Problem.NoScreenPermission.words
        screens.isEmpty() -> "This computer has no screen to show."
        Right.Control !in rights -> "This device may only look at this computer, not control it."
        !input -> "This computer does not allow control yet. Allow it there in the settings."
        else -> null
    }
}

/** Text from the computer's clipboard, empty when there is none. Not [asked] for: do not use it without asking the person. */
class Clip(val text: String, val asked: Boolean)

/**
 * Seeing and controlling one computer, from the first connection to the end. It starts by itself and lives until
 * [bye] or [Phase.Ended]; always say [bye]. Everything can be called from any thread and returns at once.
 */
class Session(
    private val computers: Computers, val id: String, painter: Painter, maxSide: Int, private val clock: Clock = Clock.System,
) {
    companion object {
        /** So long a lost line is tried again, with a pause before each try. */
        const val AGAIN_MS = 60_000L
        const val RETRY_MS = 1_000L
        /** At most so often a whole picture is asked for. */
        const val VIEW_MS = 1_000L
        /** An answer to [getClipboard] that takes longer counts as not asked for. */
        const val CLIPBOARD_MS = 10_000L
        /** After so long in the background it ends: until then the computer is busy for others. */
        const val BACKGROUND_MS = 5 * 60_000L

        const val TEXT_LOST = "Not all of the text got to the computer. Look there before you type on."
        const val CLIPBOARD_LOST = "Your clipboard may not have got to the computer. Send it again."
        const val NO_MEMORY = "This device had not enough memory for the picture of the computer."
        const val WAS_AWAY = "Disconnected, because the app was in the background for 5 minutes."
    }

    // One thing at a time and in the order of the calls, so nothing here needs a lock.
    @OptIn(ExperimentalCoroutinesApi::class)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default.limitedParallelism(1))
    private val now = MutableStateFlow(SessionState(view = View(null, maxSide.coerceIn(1, Pictures.MAX_SIDE))))
    val state: StateFlow<SessionState> = now.asStateFlow()

    private val pictures = Pictures(painter, seen = { say(Say.seen(it)) }, broken = ::askForWhole)
    /** The newest finished picture. Draw it, then call [shown]. */
    val picture: StateFlow<ScreenPicture?> get() = pictures.latest

    private val clips = Channel<Clip>(1, BufferOverflow.DROP_OLDEST)
    /** Each text goes to one collector. */
    val clipboard: Flow<Clip> = clips.receiveAsFlow()
    private var clipboardAskedAt: Long? = null

    private val yes = Channel<Unit>(Channel.CONFLATED)
    private var line: Line? = null
    private var outbox: Outbox? = null
    private var wholeAskedAt = clock.now() - VIEW_MS
    private var askingForWhole: Job? = null

    /** What was given to the [outbox] and is counted in [Line.heard]; the last text or key; the last clipboard until it is told about. */
    private var given = 0L
    private var typed = 0L
    private var clipboardSent: Long? = null

    /** The system's clock goes on while the device sleeps, unlike [Clock.System]. */
    private val awayClock: () -> Long = if (clock === Clock.System) SystemClock::elapsedRealtime else clock::now
    private var awaySince = 0L
    private var away: Job? = null

    private val running = scope.launch {
        try {
            run()
        } catch (p: Problem) {
            phase(Phase.Ended(p.words))
        } catch (_: OutOfMemoryError) {
            phase(Phase.Ended(NO_MEMORY))
        }
    }

    private fun phase(phase: Phase) = now.update { it.copy(phase = phase) }
    private fun say(message: JsonObject) { outbox?.say(message) }

    // ---- The connection

    private suspend fun run() {
        var takeOver = false
        var lost = false
        while (true) {
            val opened = try {
                if (lost) again() else computers.open(id, now.value.view.maxSide, takeOver)
            } catch (_: Problem.Busy) {
                phase(Phase.Busy)
                yes.receive()
                takeOver = true
                lost = false
                continue
            }
            takeOver = false
            val bye = talk(opened)
            if (bye != null) {
                if (bye == FromHost.Why.Removed) computers.wasRemoved(id)
                return phase(Phase.Ended(bye.words))
            }
            lost = true
        }
    }

    /** Tries until the computer answers in whatever way. */
    private suspend fun again(): Opened {
        phase(Phase.Again)
        val until = clock.now() + AGAIN_MS
        while (true) {
            clock.sleep(RETRY_MS)
            val left = until - clock.now()
            if (left <= 0) throw Problem.CutOff
            var opened: Opened? = null
            try {
                clock.within(left) { opened = computers.open(id, now.value.view.maxSide) }
                return opened!!
            } catch (_: Problem.NotReached) {
                opened?.line?.close()
            } catch (t: Throwable) {
                opened?.line?.close()
                throw t
            }
        }
    }

    /** Until the host says goodbye, and why; null when the line was only lost. */
    private suspend fun talk(opened: Opened): FromHost.Why? {
        val mine = opened.line
        val out = Outbox(clock)
        line = mine
        outbox = out
        given = 0
        typed = 0
        var bye: FromHost.Why? = null
        try {
            return coroutineScope {
                val sending = launch { out.run(mine) }
                val hearing = launch { mine.heard.collect { clipboardHeard(it) } }
                try {
                    welcome(opened.welcome)
                    while (bye == null) when (val said = mine.receive()) {
                        is FromHost.Bye -> bye = said.why
                        else -> hear(said)
                    }
                    bye
                } finally {
                    sending.cancel()
                    hearing.cancel()
                }
            }
        } catch (_: Problem.CutOff) {
            return null
        } catch (p: Problem) {
            throw if (mine.outOfMemory) OutOfMemoryError() else p
        } finally {
            // Otherwise [end] did it.
            if (line === mine) ended(mine, goodbye = bye != null)
            askingForWhole?.cancel()
            clipboardAskedAt = null
            outbox = null
            // Otherwise [bye] has it.
            if (line === mine) { line = null; mine.close() }
        }
    }

    /** What was sent on [line] and may not have arrived is told. */
    private fun ended(line: Line, goodbye: Boolean) {
        val heard = line.heard.value
        clipboardHeard(heard)
        if (clipboardSent != null) { clipboardSent = null; now.update { it.copy(notice = CLIPBOARD_LOST, news = null) } }
        if (!goodbye && typed > heard) textLost()
    }

    private fun clipboardHeard(heard: Long) {
        if (clipboardSent.let { it == null || it > heard }) return
        clipboardSent = null
        tell("Your clipboard was sent to the computer.")
    }

    private fun welcome(w: FromHost.Welcome) {
        pictures.start()
        now.update {
            it.copy(phase = Phase.Open, hostName = w.hostName, screens = w.screens, view = it.view.on(w.screens), rights = w.rights,
                locked = w.state.locked, input = w.state.input, screenForbidden = false)
        }
        sendView()
    }

    private suspend fun hear(said: FromHost) {
        val before = now.value
        when (said) {
            is Picture -> {
                pictures.add(said)
                if (before.screenForbidden) now.update { it.copy(screenForbidden = false) }
            }
            is FromHost.Screens -> {
                now.update { it.copy(screens = said.screens, view = it.view.on(said.screens)) }
                if (now.value.view != before.view) { outbox?.letGo(); sendView() }
            }
            is FromHost.Rights -> {
                now.update { it.copy(rights = said.rights) }
                if (Right.Control !in said.rights) outbox?.letGo()
                if (Right.Clipboard !in said.rights) clipboardAskedAt = null
                if (Right.See in said.rights && Right.See !in before.rights) sendView()
            }
            is FromHost.State -> {
                now.update { it.copy(locked = said.locked, input = said.input) }
                if (said.locked || !said.input) outbox?.letGo()
                if (before.locked && !said.locked) sendView()
            }
            is FromHost.Clipboard -> if (Right.Clipboard in before.rights) {
                val asked = clipboardAskedAt?.let { clock.now() - it <= CLIPBOARD_MS } == true
                clipboardAskedAt = null
                clips.trySend(Clip(said.text, asked))
            }
            is FromHost.Error ->
                if (said.problem == Problem.NoScreenPermission) now.update { it.copy(screenForbidden = true) } else notice(said.problem)
            else -> Unit
        }
    }

    /** The same screen if it is still there, else the main one. */
    private fun View.on(screens: List<Screen>) =
        copy(screen = (screens.find { it.id == screen } ?: screens.find { it.main } ?: screens.firstOrNull())?.id)

    private fun sendView() {
        val s = now.value
        if (s.paused || s.locked || Right.See !in s.rights) return
        s.view.screen?.let { pictures.asked(s.view.maxSide); say(Say.view(it, s.view.maxSide, s.view.quality, s.view.fps)) }
    }

    private fun askForWhole() {
        if (askingForWhole?.isActive == true) return
        val wait = wholeAskedAt + VIEW_MS - clock.now()
        fun ask() { wholeAskedAt = clock.now(); sendView() }
        if (wait <= 0) ask() else askingForWhole = scope.launch { clock.sleep(wait); ask() }
    }

    private fun notice(problem: Problem) = now.update { it.copy(notice = problem.words, news = null) }

    // ---- What the person does

    private fun on(block: Outbox.(SessionState) -> Unit) { scope.launch { outbox?.block(now.value) } }
    private fun control(block: Outbox.() -> Unit) = on { if (it.mayControl) block() }

    /** The yes to [Phase.Busy]: the other device loses its connection. */
    fun takeOver() {
        scope.launch {
            if (now.value.phase != Phase.Busy) return@launch
            phase(Phase.Connecting)
            yes.trySend(Unit)
        }
    }

    /** Ends everything, whatever it is doing. */
    fun bye() {
        scope.launch {
            if (now.value.phase is Phase.Ended) return@launch
            away?.cancel()
            end(null)
        }
    }

    private suspend fun end(words: String?) {
        if (now.value.phase is Phase.Ended) return
        val open = line
        if (words != null && open != null) ended(open, goodbye = false)
        line = null
        outbox = null
        running.cancel()
        phase(Phase.Ended(words))
        open?.bye()
    }

    /** Another screen or another size. Also asks once more after [SessionState.screenForbidden]. */
    fun look(screen: String? = null, maxSide: Int? = null, quality: Int? = null, fps: Int? = null) {
        scope.launch {
            val before = now.value
            val view = before.view
            now.update {
                it.copy(view = View(screen ?: view.screen, maxSide?.coerceIn(1, Pictures.MAX_SIDE) ?: view.maxSide, quality ?: view.quality, fps ?: view.fps)
                    .let { new -> if (before.phase == Phase.Open) new.on(before.screens) else new })
            }
            if (now.value.view.screen != view.screen) outbox?.letGo()
            sendView()
        }
    }

    /** The app goes to the background. */
    fun pause() {
        scope.launch {
            if (now.value.paused) return@launch
            now.update { it.copy(paused = true) }
            outbox?.letGo()
            pictures.pause()
            say(Say.pause())
            awaySince = awayClock()
            away = scope.launch { clock.sleep(BACKGROUND_MS); end(WAS_AWAY) }
        }
    }

    fun resume() {
        scope.launch {
            if (!now.value.paused || now.value.phase is Phase.Ended) return@launch
            away?.cancel()
            // Android may have held up the app, and [away] with it.
            if (awayClock() - awaySince >= BACKGROUND_MS) return@launch end(WAS_AWAY)
            now.update { it.copy(paused = false) }
            pictures.resume()
            sendView()
        }
    }

    /** [picture] is on the screen now. The host sends no more than two pictures without this. */
    fun shown(picture: ScreenPicture) { scope.launch { pictures.shown(picture) } }

    /** The window lost the focus: nothing stays held down. */
    fun focusLost() = on { letGo() }

    /** Positions are fractions of the screen that is seen, 0 to 1. Without [SessionState.mayControl] nothing is sent. */
    fun move(x: Double, y: Double) = control { move(x, y) }
    fun button(button: MouseButton, down: Boolean, x: Double, y: Double, clicks: Int = 1) = control { button(button, down, x, y, clicks) }
    /** In lines, also parts of one; positive as on a wheel turned up or left. */
    fun scroll(dx: Double, dy: Double) = control { scroll(dx, dy) }
    /** [key] is one of [org.novrin.remote.core.KeyNames]. */
    fun key(key: String, down: Boolean) = type(if (down) 1 else 0, isMissed = { down && it.phase == Phase.Again }) { key(key, down) }
    fun text(text: String) = Say.text(text).let { pieces -> type(pieces.size, isMissed = { true }) { pieces.forEach(::input) } }

    /** [block] gives [count] texts or pressed keys to the outbox. When it may not, [isMissed] tells whether people have to know. */
    private fun type(count: Int, isMissed: (SessionState) -> Boolean, block: Outbox.() -> Unit) {
        scope.launch {
            val state = now.value
            val out = outbox
            if (out != null && state.mayType) {
                out.block()
                given += count
                if (count > 0) typed = given
            } else if (isMissed(state)) {
                textLost()
            }
        }
    }

    /** Some text did not get to the computer. Nothing more is typed there until [textRead]. */
    fun loseText() { scope.launch { textLost() } }
    private fun textLost() {
        outbox?.letGo()
        now.update { it.copy(textLost = true) }
    }
    /** The person has read [TEXT_LOST]. What was typed before this still does not go. */
    fun textRead() { scope.launch { now.update { it.copy(textLost = false) } } }
    fun action(action: HostAction) = control { input(Say.action(action)) }

    /** Only when the person pressed "Send clipboard". */
    fun sendClipboard(text: String) {
        scope.launch {
            val out = outbox
            if (out == null || !now.value.mayUseClipboard) {
                if (now.value.phase == Phase.Again) now.update { it.copy(notice = CLIPBOARD_LOST, news = null) }
                return@launch
            }
            val message = Say.clipboard(text)
            try {
                Frames.json(message)
                out.say(message)
                // People hear that it was sent once the computer was heard after it.
                clipboardSent = ++given
            } catch (p: Problem.TooLong) {
                notice(p)
            }
        }
    }

    /** Only when the person pressed "Get clipboard"; the answer comes in [clipboard]. */
    fun getClipboard() = on {
        if (!it.mayUseClipboard) return@on
        clipboardAskedAt = clock.now()
        say(Say.getClipboard())
    }

    /** Shows [words] over the picture, instead of what stood there. */
    fun tell(words: String) = now.update { it.copy(notice = null, news = words) }
    fun noticed() = now.update { it.copy(notice = null, news = null) }
}
