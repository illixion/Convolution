package com.illixion.convolution.ui.pictures

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.width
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.StashAlbum
import com.illixion.convolution.data.StashPaged
import com.illixion.convolution.ui.components.AlbumCard
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SignedImage
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.theme.icons.Icons

/** The smallest an album card gets; the grid widens them to fill the row. */
private val AlbumCell = 180.dp

/** The server's galleries. */
@Composable
fun AlbumsRoute(app: AppContext) {
    val state by app.stash.stash.collectAsState()
    var term by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(state.server) { if (state.server != null) app.stash.showAlbums(term.trim()) }
    AlbumsScreen(
        configured = state.server != null,
        list = state.albums,
        searched = state.albumTerm,
        server = state.server?.let { SignedServer(it, app.stash.header) },
        term = term,
        onTerm = { term = it },
        onSearch = { app.stash.showAlbums(it.trim()) },
        onOpen = { app.navigation.push(Page.AlbumPictures(it.id, it.title)) },
        onLoadMore = app.stash::loadMoreAlbums,
        onStashSetup = { app.navigation.push(Page.StashSetup) },
    )
}

@Composable
fun AlbumsScreen(
    configured: Boolean,
    list: StashPaged<StashAlbum>,
    server: SignedServer?,
    /** The search box's text, and what the list was last searched for. */
    term: String,
    searched: String,
    onTerm: (String) -> Unit,
    onSearch: (String) -> Unit,
    onOpen: (StashAlbum) -> Unit,
    onLoadMore: () -> Unit,
    onStashSetup: () -> Unit,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(modifier.fillMaxSize()) {
        val searchWidth = searchFieldWidth(maxWidth.value).dp
        ScreenScaffold(stringResource(R.string.pictures_albums_title), tag = "albums-screen", actions = {
            if (configured) SearchField(term, onTerm, onSearch,
                stringResource(R.string.pictures_search_albums), Modifier.width(searchWidth))
        }) {
            when {
                !configured -> ConnectStash(onStashSetup)
                list.items.isNotEmpty() -> AlbumGrid(list, server, onOpen, onLoadMore)
                list.error != null -> LoadError(list.error, onLoadMore, onStashSetup)
                !list.loaded -> ProgressBar(null, Modifier.fillMaxWidth())
                searched.isNotBlank() -> EmptyState(stringResource(R.string.pictures_no_albums_match, searched),
                    Modifier.testTag("albums-empty"), icon = Icons.Regular.Search,
                    actionLabel = stringResource(R.string.pictures_clear),
                    onAction = { onTerm(""); onSearch("") })
                else -> EmptyState(stringResource(R.string.pictures_no_albums), Modifier.testTag("albums-empty"),
                    icon = Icons.Regular.Folder)
            }
        }
    }
}

@Composable
private fun AlbumGrid(
    list: StashPaged<StashAlbum>,
    server: SignedServer?,
    onOpen: (StashAlbum) -> Unit,
    onLoadMore: () -> Unit,
) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val width = albumWidth(maxWidth)
        MediaGrid(AlbumCell, onNearEnd = { if (list.canLoadMore) onLoadMore() }) {
            items(list.items, key = { it.id }) { album ->
                AlbumCard(album.title, onClick = { onOpen(album) },
                    subtitle = stringResource(R.string.pictures_count, album.count.toString()), width = width,
                    modifier = Modifier.testTag("stash-album-${album.id}")) {
                    SignedImage(server, album.thumbnailUrl, album.title, Modifier.fillMaxSize(), maxSide = 640)
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column {
                    if (list.error != null) ErrorRow(stringResource(R.string.pictures_load_failed),
                        stringResource(R.string.common_try_again), onLoadMore)
                    if (list.canLoadMore) LoadMore(onLoadMore)
                    else if (list.loading) ProgressBar(null, Modifier.fillMaxWidth())
                }
            }
        }
    }
}

/** The cell the adaptive grid makes at this width, so a card fills it. */
private fun albumWidth(available: Dp): Dp {
    val space = available - Layout.gutter * 2
    val columns = maxOf(1, ((space + Layout.cardGap) / (AlbumCell + Layout.cardGap)).toInt())
    return (space - Layout.cardGap * (columns - 1)) / columns
}

/** One album's pictures: the same grid, with the album named above it. */
@Composable
fun AlbumPicturesRoute(app: AppContext, albumId: String, title: String) =
    PictureListRoute(app, Page.AlbumPictures(albumId, title))
