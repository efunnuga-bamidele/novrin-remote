package org.novrin.remote.ui.look

import androidx.compose.ui.graphics.Color

/** The colours of one Novrin app: backdrop, accent, glow and the fill of a selected row. */
data class StylePalette(
    /** Backdrop base, linear 175deg at 0, 45%, 100%. */
    val base: List<Color>,
    /** Backdrop radial glows: top-left and bottom-right. */
    val glowA: Color,
    val glowB: Color,
    /** Accent gradient, 135deg at 0, 50%, 100%. */
    val accent: List<Color>,
    val glow: Color,
    val selected: Color,
)

/** Novrin Remote is pink (docs/design.md, "What every app shows"): main C0286F, deep 7C1650, dark 35071F, bright FF9CCB. */
val RemotePalette = StylePalette(
    base = listOf(Color(0xFF52102F), Color(0xFF35071F), Color(0xFF210413)),
    glowA = Color(0x66C0286F), glowB = Color(0x4D7C1650),
    accent = listOf(Color(0xFFD6458A), Color(0xFFC0286F), Color(0xFF7C1650)),
    glow = Color(0xBFC0286F), selected = Color(0x73C0286F),
)

/** The accent as a 135deg gradient. */
fun StylePalette.accentBrush() = cssLinear(135f, 0f to accent[0], .5f to accent[1], 1f to accent[2])
