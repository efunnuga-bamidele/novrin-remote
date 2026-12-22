package org.novrin.remote.ui.look

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/** Line icons on a 24 grid, stroke 2 with round ends. */
enum class Glyph(val d: String) {
    Chevron("M9 6l6 6-6 6"),
    Close("M6 6l12 12M18 6L6 18"),
    Search("M11 4a7 7 0 1 0 0 14a7 7 0 1 0 0-14ZM16.5 16.5L21 21"),
    External("M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"),
    Check("M6 12.5l4 4 8-9"),
    Refresh("M20 12a8 8 0 1 1-2.34-5.66M20 4v4.5h-4.5"),
    Gear(gear()),
    Menu("M4 7h16M4 12h16M4 17h16"),
    Plus("M12 5v14M5 12h14"),
    Warning("M12 4L21 19.5H3ZM12 10v4M12 16.8v.2"),
    Critical("M8 3h8l5 5v8l-5 5H8l-5-5V8ZM12 7.5v5.5M12 16.3v.2"),
    Unknown("M9 9a3 3 0 1 1 4.5 2.6c-1 .6-1.5 1.200-1.500 2.400M12 17.500v.2"),
}

/** A cog: eight teeth round a ring, a hole in the middle. */
private fun gear(): String {
    val sb = StringBuilder()
    val teeth = 8
    for (i in 0 until teeth * 4) {
        val a = 2 * PI * i / (teeth * 4) - PI / 2
        val r = if ((i / 2) % 2 == 0) 9.5 else 7.0
        val x = 12 + r * cos(a)
        val y = 12 + r * sin(a)
        sb.append(if (i == 0) "M" else "L").append("%.2f %.2f".format(java.util.Locale.ROOT, x, y))
    }
    sb.append("ZM12 9a3 3 0 1 0 0 6a3 3 0 1 0 0-6Z")
    return sb.toString()
}

@Composable
fun GlyphIcon(glyph: Glyph, modifier: Modifier = Modifier, size: Dp = 18.dp, color: Color = NovrinColors.Text2, stroke: Float = 2f) {
    val path: Path = remember(glyph) { PathParser().parsePathString(glyph.d).toPath() }
    Canvas(modifier.size(size)) {
        scale(this.size.width / 24f, this.size.height / 24f, Offset.Zero) {
            drawPath(path, color, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}
