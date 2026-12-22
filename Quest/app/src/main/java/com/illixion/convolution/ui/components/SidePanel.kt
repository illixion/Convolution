package com.illixion.convolution.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.illixion.convolution.R
import com.illixion.convolution.ui.theme.ConvolutionTheme
import metavrx.layout.compose.LocalSpatialSupported
import metavrx.layout.window.compose.SpatialWindow
import metavrx.layout.window.compose.layout.WindowAnchor
import metavrx.layout.window.compose.layout.WindowModifier
import metavrx.layout.window.compose.layout.anchor
import metavrx.layout.window.compose.layout.size
import metavrx.layout.window.compose.state.WindowFallback
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.opaqueBase
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons
import com.illixion.convolution.ui.theme.flat

/**
 * Pickers, playback info and adjustments: a window beside the app where the
 * headset has one, else a sheet down the right over a scrim. Show it by
 * composing it; [onClose] should stop doing so. [key] names the window.
 */
@Composable
fun SidePanel(
    key: String,
    title: String,
    onClose: () -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    if (LocalSpatialSupported.current) {
        SpatialWindow(key = key, modifier = WindowModifier.size(360.dp, 520.dp).anchor(WindowAnchor.End),
            fallbackStrategy = WindowFallback.Inline) {
            ConvolutionTheme { SidePanelBody(title, onClose, Modifier.fillMaxSize(), content) }
        }
    } else {
        Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false)) {
            Box(Modifier.fillMaxSize()
                .background(UiSetTheme.colorScheme.background.container.flat.copy(alpha = 0.6f))
                .clickable(remember { MutableInteractionSource() }, indication = null, onClick = onClose)) {
                SidePanelBody(title, onClose, Modifier.align(Alignment.CenterEnd).width(360.dp).fillMaxHeight()
                    // Presses on the sheet itself mustn't reach the scrim.
                    .clickable(remember { MutableInteractionSource() }, indication = null) { }, content)
            }
        }
    }
}

/** The panel itself, for a host that places it: the spatial player gives it a panel of its own. */
@Composable
fun SidePanelBody(title: String, onClose: () -> Unit, modifier: Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.opaqueBase().testTag("side-panel"),
        colors = panelColors(), shape = RectangleShape) {
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 12.dp, bottom = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f), style = UiSetTheme.typography.title, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                IconAction(Icons.Regular.Close, onClick = onClose,
                    contentDescription = stringResource(R.string.common_close),
                    modifier = Modifier.testTag("side-panel-close"), style = ButtonStyle.Secondary)
            }
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
        }
    }
}
