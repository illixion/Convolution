package com.illixion.convolution.ui.library.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.LibraryState
import com.illixion.convolution.data.Shelf as LibraryShelf
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Shelf
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.metadataLine
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.ondevice.DownloadRow
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import com.illixion.convolution.ui.components.IconAction
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The Library destination once signed in (or the server can't be reached). */
@Composable
fun LibraryHomeRoute(app: AppContext) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    val unreachable = auth as? AuthState.Unreachable
    LibraryHomeScreen(app, state, unreachable?.account?.server, downloads)
}

@Composable
private fun LibraryHomeScreen(app: AppContext, state: LibraryState, unreachable: String?, downloads: List<DownloadEntry>) {
    val navigation = app.navigation
    val open = { item: LibraryItem -> navigation.push(pageFor(item)) }
    ScreenScaffold(stringResource(R.string.library_title), tag = "library-home", actions = {
        if (unreachable == null) {
            LabelButton(label = stringResource(R.string.library_browse), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("library-browse"), onClick = { navigation.push(Page.Browse()) })
            IconAction(Icons.Regular.Search, onClick = { navigation.push(Page.Browse("search")) },
                contentDescription = stringResource(R.string.common_search), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("library-search"))
            IconAction(Icons.Regular.Refresh, onClick = app.library::refreshHome,
                contentDescription = stringResource(R.string.library_refresh), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("library-refresh"))
        }
    }) {
        LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(24.dp),
            contentPadding = PaddingValues(bottom = 24.dp)) {
            if (unreachable != null) {
                item {
                    Banner(stringResource(R.string.common_server_unreachable, unreachable),
                        Modifier.padding(horizontal = Layout.gutter),
                        actionLabel = stringResource(R.string.common_try_again), onAction = app.library::reconnect)
                }
                items(downloads, key = { it.scope + "/" + it.item.id }) { DownloadRow(app, it, Modifier.padding(horizontal = Layout.gutter)) }
                if (downloads.isEmpty()) item { EmptyState(stringResource(R.string.library_no_downloads)) }
                return@LazyColumn
            }
            val home = state.home
            val featured = home.featured.firstOrNull() ?: home.shelves.firstNotNullOfOrNull { it.items.firstOrNull() }
            if (featured != null) item { Featured(app, featured, { open(featured) }, Modifier.padding(horizontal = Layout.gutter)) }
            items(home.shelves.filter { it.items.isNotEmpty() }, key = { it.id }) { shelf ->
                Shelf(shelfTitle(shelf), Modifier.testTag("library-shelf-${shelf.id}")) {
                    items(shelf.items, key = { it.id }) { item ->
                        PosterCard(item.name, onClick = { open(item) }, subtitle = metadataLine(item),
                            progress = resumeFraction(item), badges = itemBadges(item), watched = item.played) {
                            Artwork(app.library, item, Modifier.fillMaxSize())
                        }
                    }
                }
            }
            if (home.loading && home.shelves.isEmpty()) item { LoadingSkeleton(Modifier.padding(horizontal = Layout.gutter)) }
            home.error?.let { error ->
                item {
                    ErrorRow(error.message, stringResource(R.string.common_try_again), app.library::refreshHome,
                        Modifier.padding(horizontal = Layout.gutter))
                }
            }
            if (!home.loading && home.error == null && home.shelves.all { it.items.isEmpty() } && featured == null) {
                item { EmptyState(stringResource(R.string.library_nothing_yet)) }
            }
        }
    }
}

@Composable
private fun shelfTitle(shelf: LibraryShelf): String = when (shelf.id) {
    "continue" -> stringResource(R.string.library_continue_watching)
    "up-next" -> stringResource(R.string.library_up_next)
    "recent-movies" -> stringResource(R.string.library_recent_movies)
    "recent-shows" -> stringResource(R.string.library_recent_shows)
    else -> shelf.title
}

@Composable
private fun Featured(app: AppContext, item: LibraryItem, onSelect: () -> Unit, modifier: Modifier) {
    Surface(modifier.fillMaxWidth().height(200.dp).testTag("library-featured"), onClick = onSelect,
        colors = panelColors(), shape = RoundedCornerShape(16.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Artwork(app.library, item, Modifier.width(133.dp).fillMaxHeight())
            Column(Modifier.weight(1f).padding(horizontal = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(item.name, style = UiSetTheme.typography.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(metadataLine(item), style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.surface.content.secondary)
                Text(item.overview.ifBlank { stringResource(R.string.library_featured_hint) },
                    style = UiSetTheme.typography.bodySmall, maxLines = 2, overflow = TextOverflow.Ellipsis,
                    color = UiSetTheme.colorScheme.surface.content.secondary)
            }
            LabelButton(label = stringResource(R.string.library_view_details), onClick = onSelect,
                modifier = Modifier.padding(end = 24.dp))
        }
    }
}
