package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.ErrorState
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** A collection: its banner and a grid of what's in it. */
@Composable
fun CollectionRoute(app: AppContext, collectionId: String) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    val offline = auth !is AuthState.SignedIn
    val collection = state.collections[collectionId]
    val detail = state.details[collectionId]
    val shown = collection?.collection?.takeIf { it.name.isNotEmpty() } ?: detail?.item ?: state.find(collectionId)

    LaunchedEffect(collectionId, offline) { if (!offline) app.library.openDetail(collectionId) }
    LaunchedEffect(collectionId, offline, shown != null) { if (!offline) shown?.let { app.library.openCollection(it) } }

    if (shown == null) {
        TitlePage("", "detail-screen", onBack = { app.navigation.back() }) {
            item {
                val below = Modifier.padding(start = Layout.gutter, end = Layout.gutter, top = 72.dp)
                if (detail?.error == null && !offline) LoadingSkeleton(below)
                else ErrorState(stringResource(R.string.detail_load_failed), stringResource(R.string.common_try_again),
                    { if (offline) app.library.reconnect() else app.library.openDetail(collectionId) }, below)
            }
        }
        return
    }

    val grid = rememberLazyGridState()
    val scrolled by remember(grid) { derivedStateOf { grid.firstVisibleItemIndex > 0 } }
    val titles = collection?.items
    val count = titles?.takeIf { it.loaded }?.total ?: shown.childCount
    val ready = downloads.filter { it.status == DownloadStatus.Ready }.map { it.item.id }.toSet()

    Box(Modifier.fillMaxSize().testTag("detail-screen")) {
        MediaGrid(132.dp, state = grid,
            contentPadding = PaddingValues(start = Layout.gutter, end = Layout.gutter, bottom = 32.dp),
            onNearEnd = { app.library.loadMoreCollection(collectionId) }) {
            fullWidth("header") {
                Column(Modifier.bleed(Layout.gutter), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Hero(app.library, shown, shown, shown.name,
                        listOfNotNull(titleFacts(shown).takeIf { it.isNotEmpty() },
                            count.takeIf { it > 0 }?.let { stringResource(R.string.detail_titles, it.toString()) })
                            .joinToString("  ·  "), emptyList())
                    Overview(shown.overview)
                }
            }
            if (titles == null || (!titles.loaded && titles.error == null)) {
                if (!offline) fullWidth("loading") { LoadingSkeleton() }
            } else {
                items(titles.items, key = { it.id }) { title ->
                    PosterCard(title.name, onClick = { app.navigation.push(pageFor(title)) },
                        subtitle = title.year.takeIf { it > 0 }?.toString(), progress = resumeFraction(title),
                        badges = itemBadges(title), watched = title.played, downloaded = title.id in ready) {
                        Artwork(app.library, title, Modifier.fillMaxSize())
                    }
                }
                titles.error?.let { error ->
                    fullWidth("error") {
                        ErrorRow(error.message, stringResource(R.string.common_try_again), {
                            if (titles.loaded) app.library.loadMoreCollection(collectionId)
                            else app.library.openCollection(shown)
                        })
                    }
                }
                if (titles.loaded && titles.items.isEmpty()) fullWidth("empty") {
                    Text(stringResource(R.string.detail_collection_empty), style = UiSetTheme.typography.body,
                        color = UiSetTheme.colorScheme.background.content.secondary)
                }
            }
        }
        BackBar(shown.name, scrolled, { app.navigation.back() })
    }
}

private fun LazyGridScope.fullWidth(key: String, content: @Composable () -> Unit) =
    item(key = key, span = { GridItemSpan(maxLineSpan) }) { content() }

/** Lets the banner reach past the grid's side padding to the window's edges. */
private fun Modifier.bleed(side: Dp): Modifier = layout { measurable, constraints ->
    val extra = side.roundToPx()
    val width = constraints.maxWidth + 2 * extra
    val placeable = measurable.measure(constraints.copy(minWidth = width, maxWidth = width))
    layout(constraints.maxWidth, placeable.height) { placeable.place(-extra, 0) }
}
