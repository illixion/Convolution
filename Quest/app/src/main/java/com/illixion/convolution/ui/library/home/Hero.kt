package com.illixion.convolution.ui.library.home

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.ArtworkKind
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.metadataLine
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.theme.flat
import com.illixion.convolution.ui.theme.panelColors
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

private const val SLIDE_MILLIS = 8_000L

/** Its height follows the width, but leaves room for a shelf below in a short window. */
fun heroHeight(width: Dp, viewport: Dp): Dp = minOf(width * 0.4f, viewport * 0.62f, 360.dp).coerceAtLeast(200.dp)

/** Featured titles, one at a time: they move on by themselves unless the pointer is on them. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Hero(app: AppContext, items: List<LibraryItem>, preparing: String?, viewport: Dp, modifier: Modifier = Modifier) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val height = heroHeight(maxWidth, viewport)
        val pager = rememberPagerState { items.size }
        val hover = remember { MutableInteractionSource() }
        val hovered by hover.collectIsHoveredAsState()
        val dragged by pager.interactionSource.collectIsDraggedAsState()
        // Restarts after every move, so a swipe gets its full time too.
        LaunchedEffect(pager.settledPage, items.size, hovered, dragged) {
            if (items.size < 2 || hovered || dragged) return@LaunchedEffect
            delay(SLIDE_MILLIS)
            pager.animateScrollToPage((pager.settledPage + 1) % items.size)
        }
        Column(Modifier.hoverable(hover), verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            HorizontalPager(pager, Modifier.fillMaxWidth().height(height).testTag("library-featured"),
                pageSpacing = 16.dp, key = { items[it].id }) { page ->
                Slide(app, items[page], preparing == items[page].id)
            }
            if (items.size > 1) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    repeat(items.size) { index ->
                        Box(Modifier.size(8.dp).clip(CircleShape).background(
                            if (index == pager.currentPage) UiSetTheme.colorScheme.accent.container.flat
                            else UiSetTheme.colorScheme.outline))
                    }
                }
            }
        }
    }
}

@Composable
private fun Slide(app: AppContext, item: LibraryItem, preparing: Boolean) {
    val shape = RoundedCornerShape(16.dp)
    Surface(Modifier.fillMaxSize(), colors = panelColors(), shape = shape) {
        Box(Modifier.fillMaxSize().clip(shape)) {
            if (item.backdropTag != null) {
                Artwork(app.library, item, Modifier.fillMaxSize(), kind = ArtworkKind.Backdrop, maxWidth = 1280)
                // Darkest under the words, clear over the far side of the picture.
                val shade = UiSetTheme.colorScheme.background.container.flat
                Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(
                    0f to shade.copy(alpha = 0.94f), 0.5f to shade.copy(alpha = 0.72f), 1f to Color.Transparent)))
                SlideText(app, item, preparing, Modifier.align(Alignment.BottomStart).fillMaxWidth(0.68f))
            } else {
                Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
                    Artwork(app.library, item, Modifier.fillMaxHeight().aspectRatio(2f / 3f))
                    SlideText(app, item, preparing, Modifier.weight(1f))
                }
            }
        }
    }
}

@Composable
private fun SlideText(app: AppContext, item: LibraryItem, preparing: Boolean, modifier: Modifier) {
    Column(modifier.widthIn(max = 520.dp).padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(item.name, style = UiSetTheme.typography.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
        val facts = metadataLine(item)
        if (facts.isNotEmpty()) {
            Text(facts, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.surface.content.secondary, maxLines = 1,
                overflow = TextOverflow.Ellipsis)
        }
        if (item.overview.isNotBlank()) {
            Text(item.overview, style = UiSetTheme.typography.bodySmall, maxLines = 3,
                overflow = TextOverflow.Ellipsis, color = UiSetTheme.colorScheme.surface.content.secondary)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            LabelButton(label = stringResource(
                if (item.resumeSeconds != null) R.string.library_resume else R.string.common_play),
                onClick = { app.play(item) }, enabled = !preparing,
                modifier = Modifier.testTag("library-featured-play"))
            LabelButton(label = stringResource(R.string.library_details), style = ButtonStyle.Secondary,
                onClick = { app.navigation.push(pageFor(item)) },
                modifier = Modifier.testTag("library-featured-details"))
            if (preparing) Spinner()
        }
    }
}
