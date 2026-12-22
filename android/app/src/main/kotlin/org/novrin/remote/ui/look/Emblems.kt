package org.novrin.remote.ui.look

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.semantics
import kotlinx.coroutines.launch
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos

private fun svg(d: String): Path = PathParser().parsePathString(d).toPath()

private fun rr(x: Int, y: Int, w: Int, h: Int, r: Int) =
    "M${x + r} ${y}H${x + w - r}A$r $r 0 0 1 ${x + w} ${y + r}V${y + h - r}A$r $r 0 0 1 ${x + w - r} ${y + h}" +
        "H${x + r}A$r $r 0 0 1 $x ${y + h - r}V${y + r}A$r $r 0 0 1 ${x + r} ${y}Z"

/** Emblem bodies on the 120 grid (tokens section 8): path, rotation, glyph centre. */
enum class EmblemShape(val d: String, val rotation: Float, val glyphY: Float = 60f) {
    Squircle(rr(16, 16, 88, 88, 30), -8f),
    SquircleR(rr(16, 16, 88, 88, 30), 8f),
    Disc("M60 14A46 46 0 1 1 60 106A46 46 0 1 1 60 14Z", 0f),
    Lozenge(rr(10, 28, 100, 64, 32), -10f),
}

/** White glyphs, centred on 0,0 of the 120 grid, with their stroke widths. */
enum class EmblemGlyph(val strokes: List<Pair<String, Float>>, val fills: List<String> = emptyList(), val rotation: Float = 0f) {
    House(listOf("M-22 0L0 -20L22 0" to 6f, "M-15 -4V18H15V-4" to 6f)),
    Disk(listOf("M-20 -12H20V14H-20Z" to 5.5f, "M-12 5H4" to 5.5f), listOf("M10 5A3 3 0 1 0 16 5A3 3 0 1 0 10 5Z")),
    Heat(listOf("M-6 4V-16A6 6 0 0 1 6 -16V4A11 11 0 1 1 -6 4Z" to 5f, "M0 -8V12" to 5f)),
    Apps(listOf("M-17 -17H-4V-4H-17ZM4 -17H17V-4H4ZM-17 4H-4V17H-17ZM4 4H17V17H4Z" to 5f)),
    Shield(listOf("M0 -21L18 -14V1C18 12 10 19 0 23C-10 19 -18 12 -18 1V-14Z" to 5.5f, "M-8 0L-2 6L8 -5" to 5.5f)),
    Copy(listOf("M15 -7A17 17 0 1 0 16 7" to 6.5f), listOf("M6 -18L21 -12L12 0Z")),
    Bell(listOf("M-15 11C-10 6 -12 -4 -11 -8A11 11 0 0 1 11 -8C12 -4 10 6 15 11Z" to 5.5f, "M-4 18H4" to 5.5f)),
    Phone(listOf("M-11 -21H11V21H-11Z" to 5.5f, "M-3 14H3" to 5f)),
    Dials(listOf("M-20 -10H20M-20 10H20" to 5.5f), listOf("M-12 -10A6 6 0 1 0 0 -10A6 6 0 1 0 -12 -10Z", "M2 10A6 6 0 1 0 14 10A6 6 0 1 0 2 10Z")),
    Screen(listOf("M-21 -17H21V9H-21Z" to 5.5f, "M0 9V18M-10 18H10" to 5.5f)),
    Waves(listOf("M-9 3A13 13 0 0 1 9 3" to 5.5f, "M-19 -7A27 27 0 0 1 19 -7" to 5.5f), listOf("M-4 13A4 4 0 1 0 4 13A4 4 0 1 0 -4 13Z")),
    Pulse(listOf("M-22 2H-11L-4 -15L5 15L11 2H22" to 6f)),
}

/** The emblem of each section: shape, glyph and palette. */
enum class MiniEmblem(val shape: EmblemShape, val glyph: EmblemGlyph, val palette: Palette) {
    Overview(EmblemShape.Squircle, EmblemGlyph.House, Palette.Teal),
    Disks(EmblemShape.Lozenge, EmblemGlyph.Disk, Palette.Sky),
    Temperatures(EmblemShape.Disc, EmblemGlyph.Heat, Palette.Aqua),
    Services(EmblemShape.SquircleR, EmblemGlyph.Apps, Palette.Indigo),
    Vpn(EmblemShape.Disc, EmblemGlyph.Shield, Palette.Violet),
    Backups(EmblemShape.Squircle, EmblemGlyph.Copy, Palette.Teal),
    Alerts(EmblemShape.SquircleR, EmblemGlyph.Bell, Palette.Aqua),
    PairedApps(EmblemShape.Squircle, EmblemGlyph.Phone, Palette.Sky),
    Settings(EmblemShape.Disc, EmblemGlyph.Dials, Palette.Indigo),
    Computer(EmblemShape.Squircle, EmblemGlyph.Screen, Palette.Pink),
    Waker(EmblemShape.Disc, EmblemGlyph.Waves, Palette.Pink),
    Activity(EmblemShape.SquircleR, EmblemGlyph.Pulse, Palette.Teal),
}

/** A glossy emblem (tokens section 8 recipe). [saturation] 1 = full, .45 = waiting. */
@Composable
fun Emblem(emblem: MiniEmblem, modifier: Modifier = Modifier, size: Dp = 40.dp, saturation: Float = 1f) {
    val body = svg(emblem.shape.d)
    val glyphStrokes = emblem.glyph.strokes.map { svg(it.first) to it.second }
    val glyphFills = emblem.glyph.fills.map(::svg)
    Canvas(modifier.size(size)) {
        withSaturation(saturation, 1f) {
            scale(this.size.width / 120f, this.size.height / 120f, Offset.Zero) {
                drawEmblem(emblem.shape, emblem.palette, body, glyphStrokes, glyphFills, emblem.glyph.rotation)
            }
        }
    }
}

private fun DrawScope.drawEmblem(
    shape: EmblemShape,
    p: Palette,
    body: Path,
    glyphStrokes: List<Pair<Path, Float>>,
    glyphFills: List<Path>,
    glyphRotation: Float,
) {
    // Resting drop shadow 0 6 12, c3 at .85.
    translate(0f, 6f) {
        rotate(shape.rotation, Offset(60f, 60f)) {
            drawPath(body, Brush.radialGradient(listOf(p.c3.copy(alpha = .5f), Color.Transparent), Offset(60f, 60f), 64f))
        }
    }
    rotate(shape.rotation, Offset(60f, 60f)) {
        // (1) body: linear (.15,0) > (.85,1), c1 0, c2 .48, c3 1.
        drawPath(body, Brush.linearGradient(0f to p.c1, .48f to p.c2, 1f to p.c3, start = Offset(18f, 0f), end = Offset(102f, 120f)))
        // (2) bottom shade: radial at 50% 105%, r .7, c3 .9 > 0.
        drawPath(body, Brush.radialGradient(listOf(p.c3.copy(alpha = .9f), p.c3.copy(alpha = 0f)), Offset(60f, 126f), 84f))
        // (3) top highlight: ellipse 46,20 rx 62 ry 34, white .78 > 0 downwards, clipped to the body.
        clipPath(body) {
            drawOval(
                Brush.verticalGradient(listOf(Color.White.copy(alpha = .78f), Color.Transparent), shape.glyphY - 74f, shape.glyphY - 6f),
                topLeft = Offset(46f - 62f, 20f - 34f), size = Size(124f, 68f),
            )
        }
        // Rim.
        drawPath(body, Color.White.copy(alpha = .32f), style = Stroke(1.5f))
    }
    // (5) glyph: a c3 shadow 3 below at .42, then white > #d4e0ff.
    val white = Brush.verticalGradient(listOf(Color.White, Color(0xFFD4E0FF)), -26f, 26f)
    for ((dy, brush, alpha) in listOf(Triple(3f, Brush.linearGradient(listOf(p.c3, p.c3)), .42f), Triple(0f, white, 1f))) {
        translate(60f, shape.glyphY + dy) {
            rotate(glyphRotation, Offset.Zero) {
                for ((path, w) in glyphStrokes) {
                    drawPath(path, brush, alpha, Stroke(w, cap = StrokeCap.Round, join = StrokeJoin.Round))
                }
                for (path in glyphFills) drawPath(path, brush, alpha)
            }
        }
    }
}

/** Draws [block] through a saturate/brightness filter when either is not 1 (CSS filter). */
internal fun DrawScope.withSaturation(saturation: Float, brightness: Float, block: DrawScope.() -> Unit) {
    if (saturation == 1f && brightness == 1f) {
        block()
        return
    }
    val m = ColorMatrix().apply { setToSaturation(saturation) }
    if (brightness != 1f) m.timesAssign(ColorMatrix(floatArrayOf(brightness, 0f, 0f, 0f, 0f, 0f, brightness, 0f, 0f, 0f, 0f, 0f, brightness, 0f, 0f, 0f, 0f, 0f, 1f, 0f)))
    drawIntoCanvas { c ->
        c.saveLayer(androidx.compose.ui.geometry.Rect(Offset.Zero, size), Paint().apply { colorFilter = ColorFilter.colorMatrix(m) })
        block()
        c.restore()
    }
}
