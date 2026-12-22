package org.novrin.remote.ui.look

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.LinearGradientShader
import androidx.compose.ui.graphics.Shader
import androidx.compose.ui.graphics.ShaderBrush
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

// Values from the Novrin apps design tokens (mockups/design-tokens.md). px there = dp here.

/** Colours (tokens section 1). */
object NovrinColors {
    val Base0 = Color(0xFF52102F)
    val Base1 = Color(0xFF35071F)
    val Base2 = Color(0xFF210413)

    val Text = Color(0xFFEEF2FF)
    val Text2 = Color(0xC2E2E8FF) // rgba(226,232,255,.76)
    val Text3 = Color(0x99E2E8FF) // rgba(226,232,255,.60)
    val Hairline = Color(0x1AFFFFFF)
    val Overline = Color(0xFFFF9CCB)
    val Focus = Color(0xFFFF9CCB)

    val Brand = Color(0xFFC0286F)
    val Teal = Color(0xFF2DD4BF)

    val Ok = Color(0xFF2DD4BF)
    val OkGlow = Color(0xB32DD4BF)
    val Attention = Color(0xFFFBBF24)
    val AttentionGlow = Color(0x99FBBF24)
    val Unknown = Color(0xFF94A3B8)
    val Bad = Color(0xFFF87171)
    val DotRim = Color(0x61FFFFFF) // waiting dot: 1.5 border rgba(255,255,255,.38), no fill

    val GlassBorder = Color(0x1AFFFFFF)
    val SheetBorder = Color(0x1FFFFFFF)
    val Scrim = Color(0x80040612)
    val IconButton = Color(0x0FFFFFFF)
    val ListGroup = Color(0x0DFFFFFF)
    val ListDivider = Color(0x12FFFFFF)

    val SwitchOff = Color(0x2EFFFFFF)
    val RingTrack = Color(0x24FFFFFF)
}

/** An emblem palette: c1 highlight, c2 body, c3 shadow (tokens section 1, category tiles). */
data class Palette(val c1: Color, val c2: Color, val c3: Color) {
    companion object {
        val Brand = Palette(Color(0xFFA8DCFF), Color(0xFF3554D1), Color(0xFF0F8A86))
        val Teal = Palette(Color(0xFF99F6E4), Color(0xFF14B8A6), Color(0xFF0B4F57))
        val Blue = Palette(Color(0xFFA5BDFF), Color(0xFF3554D1), Color(0xFF16206B))
        val Violet = Palette(Color(0xFFC4B5FD), Color(0xFF6D5BD6), Color(0xFF271D6E))
        val Sky = Palette(Color(0xFFA5E4FF), Color(0xFF0EA5E9), Color(0xFF0A3D6B))
        val Aqua = Palette(Color(0xFFA5F3FC), Color(0xFF0891B2), Color(0xFF0B3A52))
        val Pink = Palette(Color(0xFFFF9CCB), Color(0xFFC0286F), Color(0xFF35071F))
        val Indigo = Palette(Color(0xFFB8C4FF), Color(0xFF4F5FE0), Color(0xFF1C1F6B))
    }
}

/** Radii (tokens section 3), phone values. */
object NovrinRadii {
    val Tile = 18.dp // .vt on phone
    val Hero = 26.dp
    val Sheet = 28.dp
    val ListGroup = 16.dp
    val Button = 12.dp
    val Search = 14.dp
    val Row = 14.dp
}

/** Spacing scale (tokens section 4). */
object NovrinSpace {
    val S4 = 4.dp
    val S8 = 8.dp
    val S12 = 12.dp
    val S16 = 16.dp
    val S24 = 24.dp
    val S32 = 32.dp
    val S48 = 48.dp
    val S56 = 56.dp
    val Gutter = 16.dp // phone window gutter
    val TileGap = 8.dp // VPN phone tile gap
}

/** Motion curves (tokens section 9). */
object NovrinEasing {
    val Ease = CubicBezierEasing(.2f, .8f, .2f, 1f)
    val Spring = CubicBezierEasing(.32f, 1.22f, .48f, 1f)
}

/** Accent and component gradients. */
object NovrinBrushes {
    val Glass: Brush = cssLinear(160f, 0f to Color(0x16FFFFFF), 1f to Color(0x09FFFFFF))
    val Sheet: Brush = cssLinear(170f, 0f to Color(0xFF5E1438), 1f to Color(0xFF35071F))
}

/**
 * A CSS `linear-gradient(<angle>deg, ...)`: the gradient line runs through the centre at [angleDeg]
 * (0 = up, 90 = right) and is long enough to reach the corners, as CSS does.
 */
class CssLinearGradient(private val angleDeg: Float, private val stops: Array<out Pair<Float, Color>>) : ShaderBrush() {
    override fun createShader(size: Size): Shader {
        val a = Math.toRadians(angleDeg.toDouble())
        val dx = sin(a).toFloat()
        val dy = -cos(a).toFloat()
        val half = (abs(size.width * dx) + abs(size.height * dy)) / 2f
        val c = Offset(size.width / 2f, size.height / 2f)
        return LinearGradientShader(
            from = c - Offset(dx * half, dy * half),
            to = c + Offset(dx * half, dy * half),
            colors = stops.map { it.second },
            colorStops = stops.map { it.first },
        )
    }

    override fun equals(other: Any?) =
        other is CssLinearGradient && other.angleDeg == angleDeg && other.stops.contentEquals(stops)

    override fun hashCode() = 31 * angleDeg.hashCode() + stops.contentHashCode()
}

fun cssLinear(angleDeg: Float, vararg stops: Pair<Float, Color>): Brush = CssLinearGradient(angleDeg, stops)

/**
 * An elliptical CSS radial glow: [centre] and the radii are fractions of the box; [color] fades to
 * transparent at [fadeAt] of the radius.
 */
class EllipseRadial(
    val centre: Offset,
    val radiusX: Float,
    val radiusY: Float,
    val color: Color,
    val fadeAt: Float,
) : ShaderBrush() {
    override fun createShader(size: Size): Shader {
        val rx = radiusX * size.width
        val ry = radiusY * size.height
        val shader = androidx.compose.ui.graphics.RadialGradientShader(
            center = Offset(centre.x * size.width, centre.y * size.height * rx / ry),
            radius = rx,
            colors = listOf(color, color.copy(alpha = 0f)),
            colorStops = listOf(0f, fadeAt),
        )
        // Squash the circle into the ellipse.
        val m = android.graphics.Matrix().apply { setScale(1f, ry / rx) }
        shader.setLocalMatrix(m)
        return shader
    }

    override fun equals(other: Any?) = other is EllipseRadial && other.centre == centre &&
        other.radiusX == radiusX && other.radiusY == radiusY && other.color == color && other.fadeAt == fadeAt

    override fun hashCode() = listOf(centre, radiusX, radiusY, color, fadeAt).hashCode()
}
