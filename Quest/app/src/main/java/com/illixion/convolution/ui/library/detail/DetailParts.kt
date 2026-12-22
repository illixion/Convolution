package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.Shelf
import com.illixion.convolution.ui.components.downloadStatusText
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The row of buttons under the banner, wrapping where the window is narrow. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ActionRow(content: @Composable () -> Unit) {
    FlowRow(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        content()
    }
}

@Composable
internal fun ActionButton(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector?,
    tag: String,
    onClick: () -> Unit,
    primary: Boolean = false,
    enabled: Boolean = true,
) {
    val leading: (@Composable () -> Unit)? = if (icon == null) null
        else { { Icon(icon, contentDescription = null, modifier = Modifier.size(18.dp)) } }
    LabelButton(label = label, onClick = onClick, enabled = enabled, modifier = Modifier.testTag(tag),
        leadingIcon = leading, style = if (primary) ButtonStyle.Primary else ButtonStyle.Secondary)
}

/** Watched and Favorite, for a title or a whole series. */
@Composable
internal fun MarkButtons(library: LibraryApi, item: LibraryItem) {
    ActionButton(stringResource(if (item.played) R.string.detail_mark_unwatched else R.string.detail_mark_watched),
        Icons.Regular.CheckAlt, "detail-watched", { library.setPlayed(item, !item.played) })
    ActionButton(stringResource(if (item.favorite) R.string.detail_remove_favorite else R.string.detail_favorite),
        if (item.favorite) Icons.Regular.HeartOn else Icons.Regular.HeartOff, "detail-favorite",
        { library.setFavorite(item, !item.favorite) })
}

/** Download's state and what can be done about it: queued, percent, downloaded or failed. */
@Composable
internal fun DownloadControl(library: LibraryApi, item: LibraryItem, download: DownloadEntry?, offline: Boolean,
                             enabled: Boolean) {
    var removing by rememberSaveable { mutableStateOf(false) }
    if (download == null) {
        if (item.canDownload && !offline) ActionButton(stringResource(R.string.detail_download),
            Icons.Regular.Download, "detail-download", { library.download(item) }, enabled = enabled)
        return
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(downloadStatusText(download), Modifier.testTag("detail-download-state"),
            style = UiSetTheme.typography.bodySmall)
        when (download.status) {
            DownloadStatus.Queued, DownloadStatus.Running -> ActionButton(
                stringResource(R.string.common_cancel_download), null, "detail-download-cancel",
                { library.removeDownload(download) })
            DownloadStatus.Failed -> {
                ActionButton(stringResource(R.string.common_retry_download), Icons.Regular.Refresh,
                    "detail-download-retry", { library.retryDownload(download) })
                ActionButton(stringResource(R.string.common_remove_download), null, "detail-download-remove",
                    { removing = true })
            }
            DownloadStatus.Ready -> ActionButton(stringResource(R.string.common_remove_download),
                Icons.Regular.Trash, "detail-download-remove", { removing = true })
        }
    }
    if (removing) ConfirmDialog(
        title = stringResource(R.string.detail_delete_download_title),
        message = stringResource(R.string.detail_delete_download_message, item.name),
        confirmLabel = stringResource(R.string.detail_remove),
        onConfirm = { removing = false; library.removeDownload(download) },
        onDismiss = { removing = false },
        destructive = true)
}

@Composable
internal fun Overview(text: String, modifier: Modifier = Modifier) {
    if (text.isBlank()) return
    Text(text, modifier.padding(horizontal = Layout.gutter).testTag("detail-overview"),
        style = UiSetTheme.typography.body, color = UiSetTheme.colorScheme.background.content.secondary)
}

/** "More Like This", when the server has something to suggest. */
@Composable
internal fun MoreLikeThis(app: AppContext, similar: List<LibraryItem>) {
    if (similar.isEmpty()) return
    Shelf(stringResource(R.string.detail_more_like_this), Modifier.testTag("detail-similar")) {
        items(similar, key = { it.id }) { other ->
            PosterCard(other.name, onClick = { app.navigation.push(pageFor(other)) },
                subtitle = other.year.takeIf { it > 0 }?.toString(), progress = resumeFraction(other),
                badges = itemBadges(other), watched = other.played) {
                Artwork(app.library, other, Modifier.fillMaxSize())
            }
        }
    }
}

/** Genre, release, runtime and rating, leaving out what the server doesn't say. */
@Composable
internal fun About(item: LibraryItem) {
    val lines = listOfNotNull(
        item.genres.takeIf { it.isNotEmpty() }?.let {
            stringResource(R.string.detail_genre, it.joinToString(", "))
        },
        item.year.takeIf { it > 0 }?.let { stringResource(R.string.detail_released, it.toString()) },
        runtimeText(item.durationSeconds)?.takeIf { item.type != com.illixion.convolution.data.ItemType.Series }
            ?.let { stringResource(R.string.detail_runtime, it) },
        listOfNotNull(item.officialRating?.takeIf { it.isNotEmpty() },
            item.communityRating?.takeIf { it > 0 }?.let { stringResource(R.string.detail_star_rating, ratingText(it)) })
            .takeIf { it.isNotEmpty() }?.let { stringResource(R.string.detail_rating, it.joinToString("  ·  ")) },
    )
    if (lines.isEmpty()) return
    Column(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter).testTag("detail-about"),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        SectionHeader(stringResource(R.string.detail_about))
        lines.forEach {
            Text(it, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.background.content.secondary)
        }
    }
}
