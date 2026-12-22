package org.novrin.remote.ui.look

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/** The round button's states (tokens section 6): idle, running, connected (on), done. */
enum class ActionMode { Idle, Running, Connected, Done }

/** How a round-button label is set (tokens section 6, label fitting rule). Never truncated. */
data class ActionLabelFit(val fontSizeSp: Float, val letterSpacingEm: Float, val maxLines: Int, val softWrap: Boolean)

/** One word of 9 or more characters drops to 12 sp, tracking -0.01em, one line; anything else wraps to two. */
fun actionLabelFit(label: String): ActionLabelFit {
    val word = label.trim()
    return if (!word.contains(' ') && word.length >= 9) ActionLabelFit(12f, -0.01f, 1, false)
    else ActionLabelFit(14f, 0f, 2, true)
}

/**
 * The 100 dp round action button: halo, [ProgressRing] and gradient face per [mode], label in the
 * middle. [progress] is 0..1 and animates with [progressSpec].
 */
@Composable
fun RoundActionButton(
    label: String,
    mode: ActionMode,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    progress: Float = 0f,
    diameter: Dp = 100.dp,
    progressSpec: FiniteAnimationSpec<Float> = tween(450, easing = NovrinEasing.Ease),
) {
    val motion = LocalMotion.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) .95f else 1f, motionSpec(spring(.65f, 300f)), label = "press")
    val shown by animateFloatAsState(progress.coerceIn(0f, 1f), motionSpec(progressSpec), label = "ring")
    val palette = RemotePalette
    val halo = when (mode) {
        ActionMode.Connected -> Color(0xB32DD4BF)
        else -> palette.glow
    }
    // The glow pulses while connecting (1.6 s) and is steady otherwise; no loop without motion.
    val running = mode == ActionMode.Running && rememberLoopsAllowed()
    val haloAlpha = if (mode == ActionMode.Running) loopingFloat(.35f, .95f, 1600, rest = .55f).value else 1f
    Box(
        modifier.size(diameter + 36.dp).semantics { this[Looping] = running },
        contentAlignment = Alignment.Center,
    ) {
        // Halo: inset -18, radial glow .75 > teal .25 at 50% > transparent 70%.
        Canvas(Modifier.fillMaxSize()) {
            drawCircle(
                Brush.radialGradient(
                    0f to halo.copy(alpha = halo.alpha * haloAlpha),
                    .5f to Color(0x4014B8A6).copy(alpha = .25f * haloAlpha),
                    .7f to Color.Transparent,
                    // CSS farthest-corner: the gradient runs to the corner of the halo's square.
                    radius = size.minDimension / 2f * 1.414f,
                ),
            )
        }
        Box(
            Modifier
                .size(diameter)
                .graphicsLayer { scaleX = scale; scaleY = scale }
                .clip(CircleShape)
                .clickable(interaction, indication = null, role = Role.Button, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            ProgressRing(shown, Modifier.fillMaxSize())
            Crossfade(mode, animationSpec = motionSpec(tween(500)), label = "face") { m ->
                Canvas(Modifier.fillMaxSize().padding(diameter * 8f / 100f)) { drawFace(m, palette) }
            }
            AnimatedContent(
                label,
                transitionSpec = {
                    (fadeIn(motionSpec(motion, tween(450))) + scaleIn(motionSpec(motion, spring(.65f, 300f)), initialScale = .7f))
                        .togetherWith(fadeOut(motionSpec(motion, tween(150))))
                },
                label = "label",
            ) { text ->
                val fit = actionLabelFit(text)
                Text(
                    text,
                    Modifier.widthIn(max = 72.dp),
                    style = NovrinType.ActionLabel.copy(fontSize = fit.fontSizeSp.sp, letterSpacing = fit.letterSpacingEm.em),
                    textAlign = TextAlign.Center,
                    maxLines = fit.maxLines,
                    softWrap = fit.softWrap,
                    overflow = TextOverflow.Visible,
                )
            }
        }
    }
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawFace(mode: ActionMode, p: StylePalette) {
    val (linear, shadow, highlight) = when (mode) {
        ActionMode.Running -> Triple(
            cssLinear(150f, 0f to Color(0xFF7C1650), 1f to Color(0xFF35071F)), Color(0x59000000), .20f,
        )
        ActionMode.Connected -> Triple(
            cssLinear(150f, 0f to Color(0xFF4FE3CF), .45f to Color(0xFF14B8A6), 1f to Color(0xFF0B6F78)),
            Color(0x8014B8A6), .50f,
        )
        ActionMode.Idle, ActionMode.Done -> Triple(
            cssLinear(150f, 0f to p.accent[0], .45f to p.accent[1], 1f to p.accent[2]),
            p.glow.copy(alpha = .55f), .50f,
        )
    }
    val r = size.minDimension / 2f
    // Face shadow 0 12 30: a soft disc below the face.
    drawCircle(
        Brush.radialGradient(listOf(shadow, Color.Transparent), center + Offset(0f, 12.dp.toPx()), r + 15.dp.toPx()),
        radius = r + 15.dp.toPx(), center = center + Offset(0f, 12.dp.toPx()),
    )
    drawCircle(linear, r)
    // Highlight at 34% 24%, white > 0 at 42%.
    drawCircle(
        Brush.radialGradient(
            listOf(Color.White.copy(alpha = highlight), Color.Transparent),
            Offset(size.width * .34f, size.height * .24f), size.minDimension * .42f,
        ),
        r,
    )
    // Inset top highlight 0 1 0 white .40 (.20 running).
    drawArc(
        Color.White.copy(alpha = if (mode == ActionMode.Running) .20f else .40f), 200f, 140f, false,
        topLeft = Offset(.5.dp.toPx(), 1.dp.toPx()), size = Size(size.width - 1.dp.toPx(), size.height - 1.dp.toPx()),
        style = Stroke(1.dp.toPx()),
    )
}

/** The progress ring (round button child): stroke 3.5, white .14 track, #7aa2ff > #2dd4bf, from 12 o'clock. */
@Composable
fun ProgressRing(progress: Float, modifier: Modifier = Modifier) {
    Canvas(modifier) {
        val stroke = 3.5.dp.toPx()
        val r = size.minDimension * 47f / 104f
        val tl = Offset(center.x - r, center.y - r)
        val box = Size(r * 2, r * 2)
        drawCircle(NovrinColors.RingTrack, r, style = Stroke(stroke))
        if (progress > 0f) {
            val sweep = 360f * progress
            drawArc(Color(0x332DD4BF), -90f, sweep, false, tl, box, style = Stroke(stroke + 5.dp.toPx(), cap = StrokeCap.Round))
            drawArc(
                Brush.linearGradient(listOf(Color(0xFF9FFFF0), Color(0xFF2DD4BF)), tl, tl + Offset(box.width, box.height)),
                -90f, sweep, false, tl, box, style = Stroke(stroke, cap = StrokeCap.Round),
            )
        }
    }
}
