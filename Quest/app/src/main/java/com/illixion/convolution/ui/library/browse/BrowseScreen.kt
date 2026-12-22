package com.illixion.convolution.ui.library.browse

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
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
import com.illixion.convolution.data.CatalogSort
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.PagedList
import com.illixion.convolution.data.SearchState
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.library.WideCard
import com.illixion.convolution.ui.library.cardLine
import com.illixion.convolution.ui.theme.Layout
import kotlinx.collections.immutable.toPersistentList
import metavrx.uiset.compose.dropdown.Dropdown
import metavrx.uiset.compose.dropdown.DropdownItem

/** Search over everything, and the library by kind when nothing is being searched for. */
@Composable
fun BrowseRoute(app: AppContext, section: String?) {
    var segment by rememberSaveable { mutableStateOf(browseSection(section)) }
    var query by rememberSaveable { mutableStateOf("") }
    val state by app.library.library.collectAsState()
    val searching = query.isNotBlank()
    // A new order drops the loaded lists, so it opens the shown one again.
    LaunchedEffect(segment, state.sort) { app.library.openCatalog(segment.catalog) }

    ScreenScaffold(stringResource(R.string.library_browse_search), tag = "library-browse-screen",
        onBack = { app.navigation.back() }, actions = {
            if (!searching) SortMenu(state.sort, app.library::sortCatalogs)
        }) {
        Column(Modifier.fillMaxSize()) {
            SearchField(query, { query = it }, app.library::search, stringResource(R.string.library_search_all),
                Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp))
            if (searching) {
                SearchResults(app, state.search, query.trim())
            } else {
                SegmentedRow(
                    listOf(stringResource(R.string.library_all), stringResource(R.string.library_movies),
                        stringResource(R.string.library_shows), stringResource(R.string.library_collections)),
                    selected = segment.ordinal, onSelect = { segment = BrowseSection.entries[it] },
                    modifier = Modifier.padding(horizontal = Layout.gutter, vertical = 8.dp), tag = "browse-segment")
                val catalog = segment.catalog
                CatalogGrid(app, state.catalog(catalog), onNearEnd = { app.library.loadMore(catalog) },
                    onRetry = { app.library.refreshCatalog(catalog) })
            }
        }
    }
}

@Composable
private fun SortMenu(sort: CatalogSort, onSort: (CatalogSort) -> Unit) {
    val labels = listOf(
        CatalogSort.Title to stringResource(R.string.library_sort_title),
        CatalogSort.DateAdded to stringResource(R.string.library_sort_added),
        CatalogSort.Year to stringResource(R.string.library_sort_year),
        CatalogSort.Rating to stringResource(R.string.library_sort_rating),
    )
    val items = labels.mapIndexed { index, (_, label) -> DropdownItem(label, index.toString()) }.toPersistentList()
    Dropdown(items = items, onItemSelected = { onSort(labels[it.key.toInt()].first) },
        modifier = Modifier.width(220.dp).testTag("browse-sort"),
        selectedItem = items.getOrNull(labels.indexOfFirst { it.first == sort }))
}

@Composable
private fun CatalogGrid(app: AppContext, list: PagedList, onNearEnd: () -> Unit, onRetry: () -> Unit) {
    if (list.loading && list.items.isEmpty()) {
        ProgressBar(null, Modifier.fillMaxWidth().padding(horizontal = Layout.gutter))
    }
    if (list.loaded && list.items.isEmpty() && list.error == null) {
        EmptyState(stringResource(R.string.library_nothing_yet))
        return
    }
    MediaGrid(132.dp, onNearEnd = { if (list.canLoadMore) onNearEnd() }) {
        items(list.items, key = { it.id }) { item -> Poster(app, item) }
        footer(list, onNearEnd, onRetry)
    }
}

@Composable
private fun SearchResults(app: AppContext, search: SearchState, term: String) {
    val results = search.results
    // The field waits for a pause in typing before it asks.
    val pending = search.term != term
    if ((pending || results.loading) && results.items.isEmpty()) {
        ProgressBar(null, Modifier.fillMaxWidth().padding(horizontal = Layout.gutter))
        return
    }
    if (results.loaded && results.items.isEmpty() && results.error == null) {
        EmptyState(stringResource(R.string.library_no_results))
        return
    }
    val titles = mapOf(
        ResultGroup.Movies to stringResource(R.string.library_movies),
        ResultGroup.Shows to stringResource(R.string.library_shows),
        ResultGroup.Episodes to stringResource(R.string.library_episodes),
        ResultGroup.Collections to stringResource(R.string.library_collections),
        ResultGroup.Videos to stringResource(R.string.library_videos),
    )
    MediaGrid(132.dp, onNearEnd = { if (results.canLoadMore) app.library.loadMoreSearch() }) {
        groupResults(results.items).forEach { (group, found) ->
            item(key = "heading-${group.name}", span = { GridItemSpan(maxLineSpan) }) {
                SectionHeader(titles.getValue(group), Modifier.testTag("browse-group-${group.name}"))
            }
            if (group == ResultGroup.Episodes) {
                items(found, key = { it.id }, span = { GridItemSpan(minOf(2, maxLineSpan)) }) { item ->
                    WideCard(app.library, item, onClick = { app.navigation.push(pageFor(item)) },
                        modifier = Modifier.testTag("browse-item"))
                }
            } else {
                items(found, key = { it.id }) { item -> Poster(app, item) }
            }
        }
        footer(results, app.library::loadMoreSearch) { app.library.search(term) }
    }
}

@Composable
private fun Poster(app: AppContext, item: LibraryItem) {
    PosterCard(item.name, onClick = { app.navigation.push(pageFor(item)) }, subtitle = cardLine(item),
        progress = resumeFraction(item), badges = itemBadges(item), watched = item.played,
        modifier = Modifier.testTag("browse-item")) {
        Artwork(app.library, item, Modifier.fillMaxSize())
    }
}

private fun LazyGridScope.footer(list: PagedList, onNearEnd: () -> Unit, onRetry: () -> Unit) {
    item(span = { GridItemSpan(maxLineSpan) }) {
        Column {
            val error = list.error
            if (error != null) ErrorRow(error.message, stringResource(R.string.common_try_again), onRetry)
            if (list.canLoadMore) LoadMore(onNearEnd)
            else if (list.loading && list.items.isNotEmpty()) ProgressBar(null, Modifier.fillMaxWidth())
        }
    }
}
