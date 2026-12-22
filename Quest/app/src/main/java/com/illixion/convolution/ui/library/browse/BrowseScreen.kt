package com.illixion.convolution.ui.library.browse

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.Catalog
import com.illixion.convolution.data.CoreError
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.PagedList
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.metadataLine
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.theme.Layout

private val SEGMENTS = listOf("movies", "episodes", "search")

/** Movies, episodes and search, each paged. */
@Composable
fun BrowseRoute(app: AppContext, section: String?) {
    var segment by rememberSaveable { mutableStateOf(section?.takeIf { it in SEGMENTS } ?: "movies") }
    var query by rememberSaveable { mutableStateOf("") }
    val state by app.library.library.collectAsState()
    val catalog = when (segment) {
        "movies" -> Catalog.Movies
        "episodes" -> Catalog.Episodes
        else -> null
    }
    LaunchedEffect(catalog) { catalog?.let(app.library::openCatalog) }

    ScreenScaffold(stringResource(R.string.library_browse), tag = "library-browse-screen",
        onBack = { app.navigation.back() }) {
        Column(Modifier.fillMaxSize()) {
            SegmentedRow(
                listOf(stringResource(R.string.library_movies), stringResource(R.string.library_episodes),
                    stringResource(R.string.common_search)),
                selected = SEGMENTS.indexOf(segment), onSelect = { segment = SEGMENTS[it] },
                modifier = Modifier.padding(horizontal = Layout.gutter, vertical = 8.dp), tag = "browse-segment")
            if (catalog != null) {
                Grid(app, state.catalog(catalog), onNearEnd = { app.library.loadMore(catalog) },
                    onRetry = { app.library.refreshCatalog(catalog) })
            } else {
                SearchField(query, { query = it }, app.library::search,
                    stringResource(R.string.library_search_jellyfin),
                    Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp))
                val results = state.search.results
                Grid(app, results, onNearEnd = app.library::loadMoreSearch, onRetry = { app.library.search(query) })
            }
        }
    }
}

@Composable
private fun Grid(app: AppContext, list: PagedList, onNearEnd: () -> Unit, onRetry: () -> Unit) {
    if (list.loading && list.items.isEmpty()) ProgressBar(null, Modifier.fillMaxWidth().padding(horizontal = Layout.gutter))
    if (list.loaded && list.items.isEmpty() && list.error == null) {
        EmptyState(stringResource(R.string.library_matching_titles, "0"))
    }
    MediaGrid(132.dp, onNearEnd = { if (list.canLoadMore) onNearEnd() }) {
        items(list.items, key = { it.id }) { item ->
            PosterCard(item.name, onClick = { app.navigation.push(pageFor(item)) }, subtitle = metadataLine(item),
                progress = resumeFraction(item), badges = itemBadges(item), watched = item.played,
                modifier = Modifier.testTag("browse-item")) {
                Artwork(app.library, item, Modifier.fillMaxSize())
            }
        }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column {
                list.error?.let { ErrorRow(it.message, stringResource(R.string.common_try_again), onRetry) }
                if (list.canLoadMore) LoadMore(onNearEnd)
                else if (list.loading && list.items.isNotEmpty()) ProgressBar(null, Modifier.fillMaxWidth())
            }
        }
    }
}
