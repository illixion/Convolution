package com.illixion.convolution.ui.pictures

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.StashPicture
import com.illixion.convolution.data.StashState
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.SignedImage
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** The server thumbnails and pictures are read from. */
@Composable
internal fun signedServer(app: AppContext, state: StashState): SignedServer? =
    state.server?.let { SignedServer(it, app.stash.header) }

/** The repository's current pictures, paged; a tap opens the viewer on them. */
@Composable
internal fun PictureGrid(app: AppContext, state: StashState) {
    val list = state.pictures
    val server = signedServer(app, state)
    if (list.loading && list.items.isEmpty()) ProgressBar(null, Modifier.fillMaxWidth().padding(horizontal = Layout.gutter))
    if (list.loaded && list.items.isEmpty() && list.error == null) EmptyState(stringResource(R.string.pictures_none))
    MediaGrid(150.dp, onNearEnd = { if (list.canLoadMore) app.stash.loadMorePictures() }) {
        items(list.items, key = { it.id }) { picture ->
            PictureTile(server, picture) { app.navigation.push(Page.Viewer(state.query, picture.id)) }
        }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column {
                if (list.error != null) ErrorRow(stringResource(R.string.pictures_load_failed),
                    stringResource(R.string.common_try_again), app.stash::loadMorePictures)
                if (list.canLoadMore) LoadMore(app.stash::loadMorePictures)
                else if (list.loading && list.items.isNotEmpty()) ProgressBar(null, Modifier.fillMaxWidth())
            }
        }
    }
}

@Composable
private fun PictureTile(server: SignedServer?, picture: StashPicture, onOpen: () -> Unit) {
    val description = picture.title.ifBlank { stringResource(R.string.pictures_picture) }
    Surface(Modifier.fillMaxWidth().aspectRatio(1f).testTag("stash-item-${picture.id}"),
        shape = RoundedCornerShape(12.dp), onClick = onOpen) {
        SignedImage(server, picture.thumbnailUrl, description, Modifier.fillMaxSize().clip(RoundedCornerShape(12.dp)))
    }
}
