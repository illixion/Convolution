package com.illixion.convolution.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.opaqueBase
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons
import com.illixion.convolution.ui.theme.flat

/** Progress in the theme's colours; the UI Set has no indicator of its own. */
@Composable
fun ProgressBar(fraction: Float?, modifier: Modifier = Modifier) {
    val colors = UiSetTheme.colorScheme.progress
    if (fraction == null) {
        LinearProgressIndicator(modifier, color = colors.indicator, trackColor = colors.track)
    } else {
        LinearProgressIndicator(progress = { fraction.coerceIn(0f, 1f) }, modifier = modifier,
            color = colors.indicator, trackColor = colors.track)
    }
}

@Composable
fun Spinner(modifier: Modifier = Modifier) {
    CircularProgressIndicator(modifier.size(32.dp), color = UiSetTheme.colorScheme.progress.indicator,
        trackColor = UiSetTheme.colorScheme.progress.track)
}

/** Nothing to show, and what can be done about it. */
@Composable
fun EmptyState(
    title: String,
    modifier: Modifier = Modifier,
    message: String? = null,
    icon: ImageVector? = null,
    actionLabel: String? = null,
    onAction: () -> Unit = {},
) {
    Box(modifier.fillMaxWidth().padding(Layout.gutter), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 420.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            icon?.let {
                Icon(it, contentDescription = null, modifier = Modifier.size(48.dp),
                    tint = UiSetTheme.colorScheme.background.content.secondary)
            }
            Text(title, style = UiSetTheme.typography.title, textAlign = TextAlign.Center)
            message?.let {
                Text(it, style = UiSetTheme.typography.body, textAlign = TextAlign.Center,
                    color = UiSetTheme.colorScheme.background.content.secondary)
            }
            actionLabel?.let { LabelButton(label = it, onClick = onAction) }
        }
    }
}

/** Something failed; there is always a way on. */
@Composable
fun ErrorState(
    message: String,
    actionLabel: String,
    onAction: () -> Unit,
    modifier: Modifier = Modifier,
) {
    EmptyState(message, modifier, icon = Icons.Regular.Error, actionLabel = actionLabel, onAction = onAction)
}

/** An error inside a page that still has content above or below it. */
@Composable
fun ErrorRow(message: String, actionLabel: String, onAction: () -> Unit, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(16.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Regular.Error, contentDescription = null, tint = UiSetTheme.colorScheme.negative.content)
        Text(message, Modifier.weight(1f), style = UiSetTheme.typography.body)
        LabelButton(label = actionLabel, onClick = onAction, style = ButtonStyle.Secondary)
    }
}

/** A block the size of a card that hasn't arrived. */
@Composable
fun Skeleton(modifier: Modifier) {
    Box(modifier.clip(RoundedCornerShape(12.dp))
        .background(UiSetTheme.colorScheme.surfaceVariant.container.flat))
}

/** A shelf's worth of placeholders, for the first load of a page. */
@Composable
fun LoadingSkeleton(modifier: Modifier = Modifier, cardWidth: Int = 132, cardHeight: Int = 198, cards: Int = 5) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Skeleton(Modifier.width(180.dp).height(24.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(Layout.cardGap)) {
            repeat(cards) { Skeleton(Modifier.width(cardWidth.dp).height(cardHeight.dp)) }
        }
    }
}

/** The end of a paged list: the next page on request. */
@Composable
fun LoadMore(onClick: () -> Unit, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().padding(8.dp), contentAlignment = Alignment.Center) {
        LabelButton(label = stringResource(R.string.common_load_more), onClick = onClick, style = ButtonStyle.Secondary)
    }
}

/** A message that stays until it is acted on or dismissed, such as a quality change. */
@Composable
fun Banner(
    message: String,
    modifier: Modifier = Modifier,
    icon: ImageVector? = Icons.Regular.Warning,
    actionLabel: String? = null,
    onAction: () -> Unit = {},
    dismissLabel: String? = null,
    onDismiss: () -> Unit = {},
) {
    val shape = RoundedCornerShape(16.dp)
    Surface(modifier.fillMaxWidth().opaqueBase(shape), colors = panelColors(), shape = shape) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically) {
            icon?.let { Icon(it, contentDescription = null, tint = UiSetTheme.colorScheme.warning.content) }
            Text(message, Modifier.weight(1f), style = UiSetTheme.typography.body)
            actionLabel?.let { LabelButton(label = it, onClick = onAction) }
            dismissLabel?.let { LabelButton(label = it, onClick = onDismiss, style = ButtonStyle.Secondary) }
        }
    }
}
