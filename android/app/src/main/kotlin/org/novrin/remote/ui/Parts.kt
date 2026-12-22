package org.novrin.remote.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import org.novrin.remote.ui.look.*

/** A symbol beside words grows with them. */
val Dp.withLetters @Composable get() = this * LocalDensity.current.fontScale.coerceIn(1f, 1.6f)

/** A page that scrolls, never wider than is easy to read. */
@Composable
fun Scroll(widest: Dp = 920.dp, content: @Composable ColumnScope.() -> Unit) = Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState()), Alignment.TopStart) {
    Column(Modifier.widthIn(max = widest).fillMaxWidth().padding(NovrinSpace.Gutter), Arrangement.spacedBy(12.dp), content = content)
}

@Composable
fun Pane(modifier: Modifier = Modifier, title: String? = null, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) =
    GlassCard(modifier.fillMaxWidth(), contentPadding = PaddingValues(14.dp), onClick = onClick) {
        Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(6.dp)) {
            if (title != null) Text(title, Modifier.semantics { heading() }, style = NovrinType.TileLabel)
            content()
        }
    }

@Composable
fun Note(text: String, modifier: Modifier = Modifier, style: TextStyle = NovrinType.Body) = Text(text, modifier, NovrinColors.Text2, style = style)

@Composable
fun Chip(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true) {
    val shape = RoundedCornerShape(NovrinRadii.Button)
    Box(
        modifier.heightIn(min = 48.dp).clip(shape).background(NovrinColors.IconButton, shape).border(1.dp, NovrinColors.SheetBorder, shape)
            .clickable(enabled, role = Role.Button, onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp),
        Alignment.Center,
    ) { Text(text, color = if (enabled) NovrinColors.Text else NovrinColors.Text3, style = NovrinType.Button) }
}

/** A round button of 48 dp that is only a symbol; [label] is read aloud. */
@Composable
fun SymbolButton(glyph: Glyph, label: String, onClick: () -> Unit, turned: Boolean = false) = Box(
    Modifier.size(48.dp).clip(RoundedCornerShape(24.dp)).clickable(onClickLabel = label, role = Role.Button, onClick = onClick).semantics { contentDescription = label },
    Alignment.Center,
) { GlyphIcon(glyph, if (turned) Modifier.turned(180f) else Modifier, 22.dp.withLetters, NovrinColors.Text) }

private fun Modifier.turned(degrees: Float) = graphicsLayer { rotationZ = degrees }
