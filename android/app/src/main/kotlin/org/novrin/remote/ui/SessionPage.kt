package org.novrin.remote.ui

import android.view.Window
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusTarget
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.dp
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModelProvider
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import org.novrin.remote.RemoteApp
import org.novrin.remote.core.HostSystem
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Problem
import org.novrin.remote.core.Right
import org.novrin.remote.data.Computer
import org.novrin.remote.model.Phase
import org.novrin.remote.model.ScreenPicture
import org.novrin.remote.model.Session
import org.novrin.remote.model.SessionState
import org.novrin.remote.model.Waked
import org.novrin.remote.model.bitmap

/** The picture of the computer [id], over the whole window, as long as people are on this page. [computer] is null until the list is read. */
@Composable
fun SessionPage(id: String, computer: Computer?, wake: Waked?, remote: RemoteActions, close: () -> Unit) {
    val activity = LocalActivity.current as ComponentActivity
    val holder = remember(activity) { ViewModelProvider(activity)[SessionHolder::class.java] }
    val parts = (activity.application as RemoteApp)::parts
    val longest = LocalView.current.resources.displayMetrics.run { maxOf(widthPixels, heightPixels) }
    DisposableEffect(holder, id) {
        val watch = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_START) holder.started() else if (event == Lifecycle.Event.ON_STOP) holder.stopped()
        }
        // First of all it hears whether the window is started
        activity.lifecycle.addObserver(watch)
        holder.enter(id, Sight.side(longest, 1f), parts)
        onDispose {
            activity.lifecycle.removeObserver(watch)
            if (!activity.isChangingConfigurations) holder.leave()
        }
    }
    WholeWindow(activity.window)
    // A finger on a phone covers too much of a desktop to touch it directly
    val isPhone = LocalConfiguration.current.smallestScreenWidthDp < 600
    var touchpad by rememberSaveable { mutableStateOf(isPhone) }
    // "Connect again" is no OK to the message about lost text
    var isTextLost by rememberSaveable(id) { mutableStateOf(false) }
    val session by holder.session.collectAsState()
    // Nothing of an old session, above all no picture, may get into a new one
    key(session) {
        val state = remember { session?.state ?: MutableStateFlow<SessionState?>(null) }.collectAsState().value
        val picture = remember { session?.picture ?: MutableStateFlow<ScreenPicture?>(null) }.collectAsState().value
        val haptic = LocalHapticFeedback.current
        val hands = remember { SessionHands(session) { haptic.performHapticFeedback(HapticFeedbackType.LongPress) } }
        val typing = remember { Typing({ name, down -> session?.key(name, down) }, { session?.text(it) }, { session?.loseText() }) }
        var soft by remember { mutableStateOf(false) }
        val mayType = state?.mayType == true
        LaunchedEffect(Unit) { if (session != null && isTextLost) { isTextLost = false; session?.loseText() } }
        val focus = remember { FocusRequester() }
        TypingLife(typing, mayType, state?.phase == Phase.Again || state?.phase is Phase.Ended, soft, focus, activity.lifecycle) { soft = false }
        val actions = SessionActions(
            hands, close,
            again = { isTextLost = state?.textLost == true; if (wake?.isGoing == false) remote.closeWake(id); holder.again(Sight.side(longest, 1f), parts) },
            takeOver = { session?.takeOver() }, tryAgain = { session?.look() }, noticed = { if (state?.textLost == true) session?.textRead() else session?.noticed() }, focusLost = { typing.reset(); session?.focusLost() },
            zoomed = { zoom -> Sight.side(longest, zoom).let { if (it != state?.view?.maxSide) session?.look(maxSide = it) } },
        )
        if (picture != null) Shown(picture, session!!)
        KeepOn(state?.phase == Phase.Open)
        val words = (state?.phase as? Phase.Ended)?.words
        val name = computer?.name ?: state?.hostName ?: "your computer"
        val system = computer?.system ?: HostSystem.Unknown
        // A phone lying across has no room for more than the keys above its keyboard
        val isTight = soft && LocalConfiguration.current.screenHeightDp < 480
        Box(Modifier.focusRequester(focus).typesOn(typing, soft).focusTarget()) { SessionScreen(
            if (state?.textLost == true) state.copy(notice = Session.TEXT_LOST) else state, remember(picture) { picture?.bitmap?.asImageBitmap() }, actions, name,
            forgotUs = computer?.forgotUs == true || words == Problem.Unauthorized.words, touchpad = touchpad,
            wake = { if (computer != null) WakePart(computer, wake, remote) },
            bottomBar = {
                if (isTight) KeyRow(typing.keys, system, mayType, Modifier.padding(horizontal = 12.dp))
                else SessionBar(state, touchpad, { touchpad = it }) {
                    if (state != null) MorePart(state, name, session!!)
                    if (state != null && Right.Control in state.rights) TypingPart(typing, system, mayType, soft) { soft = it }
                }
            },
        ) }
        if (session != null) ClipboardPart(session!!, holder, name)
    }
}

/** Keeps [typing] going, and the keys of a real keyboard on this page. Nothing waits after a stop or when it [mayType] no more. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TypingLife(typing: Typing, mayType: Boolean, isCutOff: Boolean, soft: Boolean, focus: FocusRequester, life: Lifecycle, hideSoft: () -> Unit) {
    LaunchedEffect(typing) { typing.run() }
    DisposableEffect(typing, life) {
        val watch = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) typing.reset() }
        life.addObserver(watch)
        onDispose { life.removeObserver(watch) }
    }
    SideEffect {
        if (isCutOff) typing.cutOff()
        if (typing.mayControl != mayType) typing.mayControl = mayType
    }
    val isFocused = LocalWindowInfo.current.isWindowFocused
    LaunchedEffect(mayType, isFocused, soft) { if (!mayType) hideSoft() else if (isFocused) focus.requestFocus() }
    // Back closes the keyboard without a word to the app
    val isSeen by rememberUpdatedState(WindowInsets.isImeVisible)
    LaunchedEffect(soft) { if (soft) { snapshotFlow { isSeen }.run { first { it }; first { !it } }; hideSoft() } }
}

/** What the input of the screen does to [session]. */
private class SessionHands(private val session: Session?, private val feel: () -> Unit) : Hands {
    override fun move(to: Spot) { session?.move(to.x, to.y) }
    override fun button(button: MouseButton, down: Boolean, at: Spot, clicks: Int) { session?.button(button, down, at.x, at.y, clicks) }
    override fun scroll(dx: Double, dy: Double) { session?.scroll(dx, dy) }
    override fun felt() = feel()
}

/**
 * Tells [session] about [picture] at the beginning of the frame after the one that drew it: then Android has done with the
 * picture before it, which may be painted anew. One that is replaced before that still counts, so pictures never stop.
 */
@Composable
private fun Shown(picture: ScreenPicture, session: Session) {
    val newest by rememberUpdatedState(picture)
    LaunchedEffect(session) {
        snapshotFlow { newest }.collect { drawn ->
            withFrameNanos {}
            withFrameNanos {}
            session.shown(drawn)
        }
    }
}

@Composable
private fun WholeWindow(window: Window) = DisposableEffect(window) {
    val bars = WindowCompat.getInsetsController(window, window.decorView)
    bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    bars.hide(WindowInsetsCompat.Type.systemBars())
    onDispose { bars.show(WindowInsetsCompat.Type.systemBars()) }
}

@Composable
private fun KeepOn(on: Boolean) {
    val view = LocalView.current
    DisposableEffect(view, on) {
        view.keepScreenOn = on
        onDispose { view.keepScreenOn = false }
    }
}
