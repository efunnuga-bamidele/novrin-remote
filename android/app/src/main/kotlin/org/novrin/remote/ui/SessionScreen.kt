package org.novrin.remote.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import org.novrin.remote.core.Right
import org.novrin.remote.data.Computer
import org.novrin.remote.model.Phase
import org.novrin.remote.model.SessionState
import org.novrin.remote.model.Waked
import org.novrin.remote.ui.look.*

/** What the picture screen asks for. */
class SessionActions(
    val hands: Hands,
    /** Back to the computers; that ends the session. */
    val close: () -> Unit = {},
    val again: () -> Unit = {},
    val takeOver: () -> Unit = {},
    /** Asks once more for a picture that the computer did not allow. */
    val tryAgain: () -> Unit = {},
    val noticed: () -> Unit = {},
    val focusLost: () -> Unit = {},
    /** The picture is looked at so closely now. */
    val zoomed: (Float) -> Unit = {},
)

private val SessionState.isHidden get() = locked || screenForbidden || Right.See !in rights || screens.isEmpty()

/** [state] is null before there is a session. [bottomBar] lies below the picture while people have it unfolded and the computer is connected. */
@Composable
fun SessionScreen(
    state: SessionState?, bitmap: ImageBitmap?, actions: SessionActions, name: String, forgotUs: Boolean = false, touchpad: Boolean = false,
    wake: @Composable () -> Unit = {}, bottomBar: @Composable () -> Unit = {},
) {
    val phase = state?.phase ?: Phase.Connecting
    val lives = phase == Phase.Open || phase == Phase.Again
    val picture = bitmap?.takeIf { lives && !state!!.isHidden }
    var barIsOpen by rememberSaveable { mutableStateOf(true) }
    Backdrop(Modifier.fillMaxSize()) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            var size by remember { mutableStateOf(IntSize.Zero) }
            Box(Modifier.weight(1f).fillMaxWidth().onSizeChanged { size = it }) {
                if (picture != null) PictureOf(name, picture, size, state!!.mayControl, phase == Phase.Again, touchpad, actions)
                when (phase) {
                    Phase.Connecting -> Words("Connecting to $name")
                    Phase.Again -> Words("Connecting again", "The connection to $name was lost. This can take a minute.")
                    Phase.Open -> if (picture == null) {
                        if (state!!.isHidden) Words("No picture", state.hint) { if (state.screenForbidden && !state.locked && Right.See in state.rights) Chip("Try again", actions.tryAgain) }
                        else Words("Waiting for the picture")
                    }
                    Phase.Busy -> Question(
                        "$name is busy", "Another device is connected to it. If you go on, that device loses its connection.", "Take over", "Taking over",
                        actions.close, { actions.takeOver() },
                    )
                    is Phase.Ended -> Words("Not connected", phase.words ?: "The connection has ended.") {
                        if (!forgotUs) { Chip("Connect again", actions.again); wake() }
                        Chip("Back to my computers", actions.close)
                    }
                }
                (state?.notice ?: state?.news)?.let { Notice(it, state?.notice != null, actions.noticed, Modifier.align(Alignment.BottomCenter)) }
                if (phase !is Phase.Ended) Pill(barIsOpen.takeIf { lives }, { barIsOpen = !barIsOpen }, actions.close, Modifier.align(Alignment.TopCenter))
            }
            if (lives && barIsOpen) bottomBar()
        }
    }
}

@Composable
private fun PictureOf(name: String, picture: ImageBitmap, size: IntSize, mayControl: Boolean, isOld: Boolean, touchpad: Boolean, actions: SessionActions) {
    val hands = actions.hands
    val slop = LocalViewConfiguration.current.touchSlop
    val line = with(LocalDensity.current) { 24.dp.toPx() }
    val fingers = remember(hands, slop, line) { Fingers(slop, line, hands) }
    val mouse = remember(hands, slop) { Mouse(slop, hands) }
    // Before it is drawn, so that no picture is seen in the place of another one
    val fitted = remember(fingers) { mutableListOf<IntSize>() }
    val sizes = listOf(size, IntSize(picture.width, picture.height))
    if (fitted != sizes) {
        fitted.clear(); fitted += sizes
        fingers.sight = fingers.sight.sized(size.width.toFloat(), size.height.toFloat(), picture.width, picture.height)
    }
    SideEffect { fingers.touchpad = touchpad; fingers.mayControl = mayControl }

    val isFocused = LocalWindowInfo.current.isWindowFocused
    val now by rememberUpdatedState(actions)
    LaunchedEffect(isFocused) { if (!isFocused) { fingers.cancel(); mouse.gone(fingers.pointer); now.focusLost() } }
    val zoom by remember(fingers) { derivedStateOf { if (fingers.sight.zoom > 1.5f) 2f else 1f } }
    LaunchedEffect(zoom) { delay(300); now.zoomed(zoom) }

    Canvas(Modifier.fillMaxSize().clipToBounds().semantics { contentDescription = "The screen of $name" }.pictureInput(fingers, mouse, hands, line)) {
        val s = fingers.sight
        if (s.isEmpty) return@Canvas
        drawImage(
            picture, dstOffset = IntOffset(s.left.roundToInt(), s.top.roundToInt()), dstSize = IntSize(s.shownWidth.roundToInt(), s.shownHeight.roundToInt()),
            alpha = if (isOld) .3f else 1f, colorFilter = if (isOld) GREY else null, filterQuality = FilterQuality.Medium,
        )
        if (touchpad && mayControl) arrow(s.xOf(fingers.pointer), s.yOf(fingers.pointer))
    }
}

private val GREY = ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(0f) })

private val ARROW = Path().apply { moveTo(0f, 0f); lineTo(0f, 17f); lineTo(4.5f, 13f); lineTo(7.5f, 19.5f); lineTo(10.5f, 18.2f); lineTo(7.6f, 11.8f); lineTo(13f, 11.8f); close() }

/** Its point is at [x], [y]. */
private fun DrawScope.arrow(x: Float, y: Float) = translate(x, y) {
    scale(density * 1.3f, androidx.compose.ui.geometry.Offset.Zero) {
        drawPath(ARROW, Color.Black, style = Stroke(3f, join = StrokeJoin.Round))
        drawPath(ARROW, Color.White)
    }
}

/** Words in the middle, where the picture is not or not now. */
@Composable
private fun Words(title: String, text: String? = null, more: @Composable ColumnScope.() -> Unit = {}) =
    // Below the pill, also when large letters need the whole height
    Box(Modifier.fillMaxSize().padding(top = 60.dp.withLetters), Alignment.Center) {
        Box(Modifier.verticalScroll(rememberScrollState()).padding(NovrinSpace.Gutter)) {
            GlassCard(Modifier.widthIn(max = 460.dp), NovrinRadii.Hero, PaddingValues(20.dp), NovrinBrushes.Sheet, NovrinColors.SheetBorder) {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Column(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }, Arrangement.spacedBy(6.dp)) {
                        Text(title, Modifier.semantics { heading() }, style = NovrinType.SheetTitle)
                        if (text != null) Note(text)
                    }
                    more()
                }
            }
        }
    }

@Composable
private fun Notice(words: String, isTrouble: Boolean, read: () -> Unit, modifier: Modifier) =
    GlassCard(modifier.padding(12.dp).widthIn(max = 460.dp), contentPadding = PaddingValues(14.dp), fill = NovrinBrushes.Sheet, border = NovrinColors.SheetBorder) {
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (isTrouble) Trouble(words) else Text(words, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = NovrinType.BodyStrong)
            Chip("OK", read)
        }
    }

/** Always there while something goes on. [barIsOpen] is null while there is no bar to fold. */
@Composable
private fun Pill(barIsOpen: Boolean?, fold: () -> Unit, disconnect: () -> Unit, modifier: Modifier) {
    val shape = RoundedCornerShape(24.dp)
    Row(modifier.padding(6.dp).clip(shape).background(Color(0xE035071F), shape).border(1.dp, NovrinColors.SheetBorder, shape), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.heightIn(min = 48.dp).clickable(role = Role.Button, onClick = disconnect).padding(horizontal = 16.dp), Alignment.Center) { Text("Disconnect", style = NovrinType.Button) }
        if (barIsOpen != null) {
            val label = if (barIsOpen) "Hide the bar" else "Show the bar"
            Box(Modifier.size(48.dp).clickable(onClickLabel = label, role = Role.Button, onClick = fold).semantics { contentDescription = label }, Alignment.Center) {
                GlyphIcon(Glyph.Chevron, Modifier.graphicsLayer { rotationZ = if (barIsOpen) 90f else -90f }, 20.dp.withLetters, NovrinColors.Text)
            }
        }
    }
}

/** What lies below the picture: why something is missing, how fingers work, and [more]. */
@Composable
fun SessionBar(state: SessionState?, touchpad: Boolean, setTouchpad: (Boolean) -> Unit, more: @Composable () -> Unit = {}) {
    if (state == null) return
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), Arrangement.spacedBy(6.dp)) {
        if (!state.isHidden) state.hint?.let { Note(it) }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            if (Right.Control in state.rights) Row(
                Modifier.heightIn(min = 48.dp).toggleable(touchpad, role = Role.Switch, onValueChange = setTouchpad), Arrangement.spacedBy(10.dp), Alignment.CenterVertically,
            ) { NovrinSwitch(touchpad, null); Text("Touchpad", style = NovrinType.Button) }
            more()
        }
    }
}

/** On the way back from a computer that sleeps. */
@Composable
internal fun WakePart(computer: Computer, wake: Waked?, remote: RemoteActions) {
    if (wake?.isGoing != true) Chip("Wake", { remote.wake(computer.id) })
    if (wake != null) WakeSteps(computer, wake, remote)
}
