package com.illixion.convolution.ui.theme

import androidx.compose.foundation.background
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.dp
import androidx.compose.material3.darkColorScheme as materialDarkColorScheme
import metavrx.uiset.compose.SurfaceColors
import metavrx.uiset.compose.theme.BrushSpec
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.darkColorScheme

/**
 * The app's one theme: Meta's dark scheme with its default accent. Every
 * activity and spatial window draws inside it. Screens read
 * `UiSetTheme.colorScheme` and never name a colour of their own.
 */
@Composable
fun ConvolutionTheme(content: @Composable () -> Unit) {
    UiSetTheme(colorScheme = darkColorScheme()) { MaterialBridge(content) }
}

/**
 * The few Material pieces left (progress bars, the speed menu) take the UI Set's
 * colours, so no Material default, purple included, can show through.
 */
@Composable
private fun MaterialBridge(content: @Composable () -> Unit) {
    val ui = UiSetTheme.colorScheme
    val accent = ui.accent.container.flat
    val onAccent = ui.accent.content.primary
    val muted = ui.accentMuted.container.flat
    val selected = ui.selected.container.flat
    val surface = ui.surface.container.flat
    val variant = ui.surfaceVariant.container.flat
    val scheme = materialDarkColorScheme(
        primary = accent, onPrimary = onAccent,
        primaryContainer = muted, onPrimaryContainer = ui.accentMuted.content.primary,
        inversePrimary = accent,
        secondary = accent, onSecondary = onAccent,
        secondaryContainer = selected, onSecondaryContainer = ui.selected.content.primary,
        tertiary = accent, onTertiary = onAccent,
        tertiaryContainer = muted, onTertiaryContainer = ui.accentMuted.content.primary,
        background = ui.background.container.flat, onBackground = ui.background.content.primary,
        surface = surface, onSurface = ui.surface.content.primary,
        surfaceVariant = variant, onSurfaceVariant = ui.surfaceVariant.content.secondary,
        surfaceTint = accent,
        inverseSurface = ui.surface.content.primary, inverseOnSurface = surface,
        surfaceBright = variant, surfaceDim = surface,
        surfaceContainerLowest = surface, surfaceContainerLow = surface, surfaceContainer = variant,
        surfaceContainerHigh = variant, surfaceContainerHighest = variant,
        error = ui.negative.content, onError = ui.negative.onContainer,
        errorContainer = ui.negative.container, onErrorContainer = ui.negative.onContainer,
        outline = ui.outline, outlineVariant = ui.divider,
    )
    MaterialTheme(colorScheme = scheme, content = content)
}

/** The layout's fixed measures; type and colour come from the UI Set theme. */
object Layout {
    /** The space beside a page's content. */
    val gutter = 24.dp
    /** Between cards and between rows of them. */
    val cardGap = 16.dp
    /** Meta's floor for anything that can be pressed. */
    val minTarget = 48.dp
    /** Transport controls and Play. */
    val primaryTarget = 60.dp
}

/** A container's colour where Compose wants a flat one; a gradient gives its first stop. */
val BrushSpec.flat: Color get() = colors[0]

/** The UI Set's surfaces are translucent. Over video, or as a window of their own, they need this underneath. */
@Composable
fun Modifier.opaqueBase(shape: Shape = RectangleShape): Modifier =
    background(UiSetTheme.colorScheme.background.container.brush, shape)

/** The surface role as the UI Set's `Surface` takes it: cards, sheets and bars. */
@Composable
fun panelColors(): SurfaceColors = UiSetTheme.colorScheme.surface.let { SurfaceColors(it.container, it.content) }
