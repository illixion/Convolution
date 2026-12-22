package com.illixion.convolution.ui.pictures

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.GridLayout
import com.illixion.convolution.data.StashPaged
import com.illixion.convolution.data.StashPicture
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadMore
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.SignedImage
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.flat
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** A tile's smallest side in the square grid, and a row's preferred height in the other. */
private val SquareCell = 150.dp
private val RowHeight = 170.dp

private val TileShape = RoundedCornerShape(12.dp)

/** The pictures, paged: squares, or justified rows at each picture's own ratio. */
@Composable
internal fun PictureGrid(
    list: StashPaged<StashPicture>,
    server: SignedServer?,
    layout: GridLayout,
    titles: Boolean,
    onOpen: (StashPicture) -> Unit,
    onMenu: (StashPicture) -> Unit,
    onLoadMore: () -> Unit,
) {
    val nearEnd = { if (list.canLoadMore) onLoadMore() }
    BoxWithConstraints(Modifier.fillMaxSize().testTag("pictures-grid-${layout.name.lowercase()}")) {
        when (layout) {
            GridLayout.Square -> MediaGrid(SquareCell, onNearEnd = nearEnd) {
                items(list.items, key = { it.id }) { picture ->
                    PictureTile(picture, server, titles, maxSide = 384, onOpen, onMenu,
                        Modifier.fillMaxWidth().aspectRatio(1f))
                }
                pagingFooter(list, onLoadMore)
            }
            GridLayout.Original -> {
                val width = (maxWidth - Layout.gutter * 2).value
                val gap = Layout.cardGap.value
                val rows = remember(list.items, width) {
                    val target = JustifiedRows.targetHeight(width, RowHeight.value, minPerRow = 3, spacing = gap)
                    JustifiedRows.rows(list.items.map { it.aspect() }, width, target, gap)
                }
                MediaGrid(SquareCell, onNearEnd = nearEnd) {
                    items(rows, key = { list.items[it.cells.first().index].id },
                        span = { GridItemSpan(maxLineSpan) }) { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(Layout.cardGap)) {
                            row.cells.forEach { cell ->
                                PictureTile(list.items[cell.index], server, titles, maxSide = 640, onOpen, onMenu,
                                    Modifier.width(cell.width.dp).height(row.height.dp))
                            }
                        }
                    }
                    pagingFooter(list, onLoadMore)
                }
            }
        }
    }
}

/** A failed page, the next one, or its progress, at the end of the grid. */
private fun LazyGridScope.pagingFooter(list: StashPaged<StashPicture>, onLoadMore: () -> Unit) {
    item(span = { GridItemSpan(maxLineSpan) }) {
        Column {
            if (list.error != null) ErrorRow(stringResource(R.string.pictures_load_failed),
                stringResource(R.string.common_try_again), onLoadMore)
            if (list.canLoadMore) LoadMore(onLoadMore)
            else if (list.loading) ProgressBar(null, Modifier.fillMaxWidth())
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PictureTile(
    picture: StashPicture,
    server: SignedServer?,
    showTitle: Boolean,
    maxSide: Int,
    onOpen: (StashPicture) -> Unit,
    onMenu: (StashPicture) -> Unit,
    modifier: Modifier,
) {
    val description = picture.title.ifBlank { stringResource(R.string.pictures_picture) }
    Box(modifier.testTag("stash-item-${picture.id}").clip(TileShape)
        .combinedClickable(onClick = { onOpen(picture) }, onLongClick = { onMenu(picture) })) {
        SignedImage(server, picture.thumbnailUrl, description, Modifier.fillMaxSize(), maxSide = maxSide)
        if (showTitle && picture.title.isNotBlank()) {
            val role = UiSetTheme.colorScheme.onMedia
            Text(picture.title, Modifier.align(Alignment.BottomStart).fillMaxWidth().background(role.container.flat)
                .padding(horizontal = 8.dp, vertical = 4.dp), style = UiSetTheme.typography.caption,
                color = role.content.primary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}
