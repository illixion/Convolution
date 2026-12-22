package com.illixion.convolution.ui.library.home

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.LibraryState
import com.illixion.convolution.data.Shelf as LibraryShelf
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Shelf
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.downloadStatusText
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.library.WideCard
import com.illixion.convolution.ui.library.cardLine
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.icons.Icons

/** The shelves whose cards start playing when selected. */
private val RESUME_SHELVES = setOf("continue", "up-next")

/** The Library destination once signed in (or the server can't be reached). */
@Composable
fun LibraryHomeRoute(app: AppContext) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    LibraryHomeScreen(app, state, (auth as? AuthState.Unreachable)?.account?.server, downloads)
}

@Composable
private fun LibraryHomeScreen(app: AppContext, state: LibraryState, unreachable: String?,
                              downloads: List<DownloadEntry>) {
    val navigation = app.navigation
    var menu by rememberSaveable { mutableStateOf<String?>(null) }
    val downloaded = remember(downloads) {
        downloads.filter { it.status == DownloadStatus.Ready }.mapTo(HashSet()) { it.item.id }
    }
    ScreenScaffold(stringResource(R.string.library_title), tag = "library-home", actions = {
        if (unreachable == null) {
            LabelButton(label = stringResource(R.string.library_browse_search), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("library-browse"), onClick = { navigation.push(Page.Browse()) })
            IconAction(Icons.Regular.Refresh, onClick = app.library::refreshHome,
                contentDescription = stringResource(R.string.library_refresh), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("library-refresh"))
        }
    }) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val viewport = maxHeight
            LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(24.dp),
                contentPadding = PaddingValues(bottom = 24.dp)) {
                if (unreachable != null) {
                    item {
                        Banner(stringResource(R.string.common_server_unreachable, unreachable),
                            Modifier.padding(horizontal = Layout.gutter).testTag("library-unreachable"),
                            actionLabel = stringResource(R.string.common_try_again), onAction = app.library::reconnect)
                    }
                    item { DownloadShelf(app, downloads) }
                    return@LazyColumn
                }
                val home = state.home
                val featured = home.featured.ifEmpty {
                    listOfNotNull(home.shelves.firstNotNullOfOrNull { it.items.firstOrNull() })
                }
                if (featured.isNotEmpty()) item(key = "hero") {
                    Hero(app, featured, state.preparingItemId, viewport,
                        Modifier.padding(horizontal = Layout.gutter))
                }
                items(home.shelves.filter { it.items.isNotEmpty() }, key = { it.id }) { shelf ->
                    HomeShelf(app, shelf, state.preparingItemId, downloaded, onMenu = { menu = it.id })
                }
                if (home.loading && home.shelves.isEmpty()) {
                    item { LoadingSkeleton(Modifier.padding(horizontal = Layout.gutter)) }
                }
                home.error?.let { error ->
                    item {
                        ErrorRow(error.message, stringResource(R.string.common_try_again), app.library::refreshHome,
                            Modifier.padding(horizontal = Layout.gutter))
                    }
                }
                if (home.incomplete && home.error == null) {
                    item {
                        ErrorRow(stringResource(R.string.library_partial_home),
                            stringResource(R.string.common_try_again), app.library::refreshHome,
                            Modifier.padding(horizontal = Layout.gutter))
                    }
                }
                if (!home.loading && home.error == null && featured.isEmpty()) {
                    item { EmptyState(stringResource(R.string.library_nothing_yet)) }
                }
            }
        }
    }
    menu?.let { id ->
        val item = state.find(id)
        if (item == null) menu = null else ItemMenu(app, item) { menu = null }
    }
}

@Composable
private fun HomeShelf(app: AppContext, shelf: LibraryShelf, preparing: String?, downloaded: Set<String>,
                      onMenu: (LibraryItem) -> Unit) {
    val resume = shelf.id in RESUME_SHELVES
    Shelf(shelfTitle(shelf), Modifier.testTag("library-shelf-${shelf.id}")) {
        items(shelf.items, key = { it.id }) { item ->
            if (resume) {
                WideCard(app.library, item, onClick = { app.play(item) }, downloaded = item.id in downloaded,
                    onLongClick = { onMenu(item) }) {
                    if (preparing == item.id) Spinner(Modifier.align(Alignment.Center))
                }
            } else {
                PosterCard(item.name, onClick = { app.navigation.push(pageFor(item)) }, subtitle = cardLine(item),
                    progress = resumeFraction(item), badges = itemBadges(item), watched = item.played,
                    downloaded = item.id in downloaded) {
                    Artwork(app.library, item, Modifier.fillMaxSize())
                }
            }
        }
    }
}

/** What still plays while the server is away. */
@Composable
private fun DownloadShelf(app: AppContext, downloads: List<DownloadEntry>) {
    if (downloads.isEmpty()) {
        EmptyState(stringResource(R.string.library_no_downloads))
        return
    }
    Shelf(stringResource(R.string.library_downloads), Modifier.testTag("library-shelf-downloads")) {
        items(downloads, key = { it.scope + "/" + it.item.id }) { entry ->
            val ready = entry.status == DownloadStatus.Ready
            PosterCard(entry.item.name, onClick = {
                if (ready) app.play(entry.item) else app.navigation.select(Destination.OnDevice)
            }, subtitle = downloadStatusText(entry), downloaded = ready) {
                Artwork(app.library, entry.item, Modifier.fillMaxSize())
            }
        }
    }
}

/** What a long press on a resume card offers. */
@Composable
private fun ItemMenu(app: AppContext, item: LibraryItem, onDismiss: () -> Unit) {
    ChoiceDialog(
        title = item.name,
        choices = listOf(
            Choice("details", stringResource(R.string.library_details)),
            Choice("watched", stringResource(
                if (item.played) R.string.library_mark_unwatched else R.string.library_mark_watched)),
        ),
        selected = null,
        onSelect = { key ->
            onDismiss()
            if (key == "details") app.navigation.push(pageFor(item)) else app.library.setPlayed(item, !item.played)
        },
        onDismiss = onDismiss,
    )
}

@Composable
private fun shelfTitle(shelf: LibraryShelf): String = when (shelf.id) {
    "continue" -> stringResource(R.string.library_continue_watching)
    "up-next" -> stringResource(R.string.library_up_next)
    "recent-movies" -> stringResource(R.string.library_recent_movies)
    "recent-shows" -> stringResource(R.string.library_recent_shows)
    else -> shelf.title
}
