package org.novrin.remote.ui.look

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp

/** The phone type scale (tokens section 2). Weight 750 is set as 750; Android picks the nearest face. */
object NovrinType {
    private fun style(size: Int, weight: Int, line: Int, color: Color = NovrinColors.Text, tracking: Float = 0f) = TextStyle(
        fontSize = size.sp,
        fontWeight = FontWeight(weight),
        lineHeight = line.sp,
        letterSpacing = tracking.em,
        color = color,
        lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None),
    )

    /** Idle hero headline, 34/750/40. */
    val Hero = style(34, 750, 40, tracking = -0.02f)

    /** VPN hero title ("Not connected"), 22/28 on phone. */
    val HeroTitle = style(22, 750, 28, tracking = -0.01f)

    /** App bar title ("Novrin VPN"). */
    val AppBar = style(17, 700, 22)

    /** Sheet heading, 22/700/28. */
    val SheetTitle = style(22, 700, 28)

    /** Tile label (.vt-label): 13/600/16, secondary. */
    val TileLabel = style(13, 600, 16, NovrinColors.Text2)

    /** Tile value (.vt-val): 17/700/22 ("Germany, Berlin", "Imported" is 15 on phone). */
    val TileValue = style(17, 700, 22)

    /** Body, 14/400/20; list rows. */
    val Body = style(14, 400, 20)

    /** Emphasised body (row titles), 14/600/20. */
    val BodyStrong = style(14, 600, 20)

    /** Caption, 12/400/16, tertiary. */
    val Caption = style(12, 400, 16, NovrinColors.Text3)

    /** Overline, 11/700/14, +0.07em, uppercase (callers upper-case the text). */
    val Overline = style(11, 700, 14, NovrinColors.Overline, tracking = 0.07f)

    /** Button, 14/600. */
    val Button = style(14, 600, 18)

    /** Round action button label, 14/700/17 white with a soft shadow. */
    val ActionLabel = style(14, 700, 17, Color.White).copy(
        shadow = Shadow(Color(0x4D000000), Offset(0f, 1f), 6f),
    )
}

private val Scheme = darkColorScheme(
    primary = NovrinColors.Brand,
    onPrimary = Color.White,
    primaryContainer = Color(0xFF52102F),
    onPrimaryContainer = NovrinColors.Text,
    secondary = NovrinColors.Teal,
    onSecondary = NovrinColors.Base2,
    tertiary = NovrinColors.Overline,
    background = NovrinColors.Base2,
    onBackground = NovrinColors.Text,
    surface = NovrinColors.Base1,
    onSurface = NovrinColors.Text,
    surfaceVariant = Color(0xFF52102F),
    onSurfaceVariant = NovrinColors.Text2,
    surfaceContainerHigh = Color(0xFF52102F),
    outline = NovrinColors.Hairline,
    outlineVariant = NovrinColors.Hairline,
    error = NovrinColors.Bad,
    scrim = NovrinColors.Scrim,
)

private val Type = Typography(
    headlineLarge = NovrinType.Hero,
    headlineSmall = NovrinType.SheetTitle,
    titleLarge = NovrinType.HeroTitle,
    titleMedium = NovrinType.TileValue,
    titleSmall = NovrinType.BodyStrong,
    bodyLarge = NovrinType.Body.copy(fontSize = 15.sp, lineHeight = 22.sp),
    bodyMedium = NovrinType.Body,
    bodySmall = NovrinType.Caption,
    labelLarge = NovrinType.Button,
    labelMedium = NovrinType.TileLabel,
    labelSmall = NovrinType.Overline,
)

/** Whether ambient and transition animation runs (false when the person turned animations off). */
val LocalMotion = staticCompositionLocalOf { true }

/**
 * Novrin's look: dark only, no dynamic colour, in the pink of Novrin Remote ([RemotePalette]). [motion] defaults to the platform setting
 * (Settings.Global.ANIMATOR_DURATION_SCALE; 0 means no motion).
 */
@Composable
fun NovrinTheme(
    motion: Boolean = rememberMotionEnabled(),
    content: @Composable () -> Unit,
) {
    MaterialTheme(colorScheme = Scheme, typography = Type) {
        CompositionLocalProvider(LocalMotion provides motion, content = content)
    }
}
