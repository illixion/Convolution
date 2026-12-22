package com.illixion.convolution.ui.pictures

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
import com.illixion.convolution.data.StashQuery
import com.illixion.convolution.ui.components.AlbumCard
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SignedImage
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout

/** The server's galleries. */
@Composable
fun AlbumsRoute(app: AppContext) {
    val state by app.stash.stash.collectAsState()
    var term by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(state.server) { if (state.server != null) app.stash.showAlbums(term.trim()) }
    ScreenScaffold(stringResource(R.string.pictures_albums_title), tag = "albums-screen", actions = {
        if (state.server != null) StashSettingsAction(app)
    }) {
        if (state.server == null) {
            ConnectStash(app)
            return@ScreenScaffold
        }
        val list = state.albums
        val server = signedServer(app, state)
        Column(Modifier.fillMaxSize()) {
            SearchField(term, { term = it }, { app.stash.showAlbums(it.trim()) },
                stringResource(R.string.pictures_search_albums),
                Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp))
            if (list.loading && list.items.isEmpty()) ProgressBar(null,
                Modifier.fillMaxWidth().padding(horizontal = Layout.gutter))
            if (list.loaded && list.items.isEmpty() && list.error == null) {
                EmptyState(stringResource(R.string.pictures_no_albums))
            }
            MediaGrid(180.dp, onNearEnd = { if (list.canLoadMore) app.stash.loadMoreAlbums() }) {
                items(list.items, key = { it.id }) { album ->
                    AlbumCard(album.title, onClick = { app.navigation.push(Page.AlbumPictures(album.id, album.title)) },
                        subtitle = stringResource(R.string.pictures_count, album.count.toString()),
                        modifier = Modifier.testTag("stash-album-${album.id}")) {
                        SignedImage(server, album.thumbnailUrl, album.title, Modifier.fillMaxSize())
                    }
                }
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column {
                        if (list.error != null) ErrorRow(stringResource(R.string.pictures_load_failed),
                            stringResource(R.string.common_try_again), app.stash::loadMoreAlbums)
                        if (list.canLoadMore) LoadMore(app.stash::loadMoreAlbums)
                    }
                }
            }
        }
    }
}

/** One album's pictures. */
@Composable
fun AlbumPicturesRoute(app: AppContext, albumId: String, title: String) {
    val state by app.stash.stash.collectAsState()
    LaunchedEffect(state.server, albumId) { if (state.server != null) app.stash.show(StashQuery(albumId = albumId)) }
    ScreenScaffold(title, tag = "album-screen", onBack = { app.navigation.back() }) {
        if (state.server == null) ConnectStash(app)
        // Until the repository has moved on to this album, it still holds another list.
        else if (state.query.albumId == albumId) PictureGrid(app, state)
    }
}
