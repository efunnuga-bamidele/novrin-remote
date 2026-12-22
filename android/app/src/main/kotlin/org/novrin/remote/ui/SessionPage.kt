package org.novrin.remote.ui

import android.view.Window
import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivity
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.ViewModelProvider
import kotlinx.coroutines.flow.MutableStateFlow
import org.novrin.remote.RemoteApp
import org.novrin.remote.core.MouseButton
import org.novrin.remote.core.Problem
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
    val session by holder.session.collectAsState()
    // Nothing of an old session, above all no picture, may get into a new one
    key(session) {
        val state = remember { session?.state ?: MutableStateFlow<SessionState?>(null) }.collectAsState().value
        val picture = remember { session?.picture ?: MutableStateFlow<ScreenPicture?>(null) }.collectAsState().value
        val haptic = LocalHapticFeedback.current
        val hands = remember { SessionHands(session) { haptic.performHapticFeedback(HapticFeedbackType.LongPress) } }
        val actions = SessionActions(
            hands, close,
            again = { if (wake?.isGoing == false) remote.closeWake(id); holder.again(Sight.side(longest, 1f), parts) },
            takeOver = { session?.takeOver() }, tryAgain = { session?.look() }, noticed = { session?.noticed() }, focusLost = { session?.focusLost() },
            zoomed = { zoom -> Sight.side(longest, zoom).let { if (it != state?.view?.maxSide) session?.look(maxSide = it) } },
        )
        if (picture != null) Shown(picture, session!!)
        KeepOn(state?.phase == Phase.Open)
        val words = (state?.phase as? Phase.Ended)?.words
        SessionScreen(
            state, remember(picture) { picture?.bitmap?.asImageBitmap() }, actions, computer?.name ?: state?.hostName ?: "your computer",
            forgotUs = computer?.forgotUs == true || words == Problem.Unauthorized.words, touchpad = touchpad,
            wake = { if (computer != null) WakePart(computer, wake, remote) },
            bottomBar = { SessionBar(state, touchpad, { touchpad = it }) },
        )
    }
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
