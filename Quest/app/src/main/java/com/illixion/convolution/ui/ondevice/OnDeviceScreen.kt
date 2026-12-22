package com.illixion.convolution.ui.ondevice

import android.text.format.Formatter
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.MediaGrid
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.downloadStatusText
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.pageFor
import com.illixion.convolution.ui.theme.Layout
import kotlinx.collections.immutable.toPersistentList
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.dropdown.Dropdown
import metavrx.uiset.compose.dropdown.DropdownItem
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

private val CARD = 160.dp

private val DownloadEntry.key get() = scope + "/" + item.id

/** What can be played without a server. */
@Composable
fun OnDeviceRoute(app: AppContext) {
    val downloads by app.library.downloads.collectAsState()
    var query by rememberSaveable { mutableStateOf("") }
    var kind by rememberSaveable { mutableStateOf(DownloadKind.All) }
    var sort by rememberSaveable { mutableStateOf(DownloadSort.Recent) }
    var menu by rememberSaveable { mutableStateOf<String?>(null) }
    var removing by rememberSaveable { mutableStateOf<String?>(null) }

    ScreenScaffold(stringResource(R.string.library_on_device_title), tag = "ondevice-screen", actions = {
        if (downloads.isNotEmpty()) SortMenu(sort) { sort = it }
    }) {
        if (downloads.isEmpty()) {
            EmptyState(stringResource(R.string.library_no_downloads))
            return@ScreenScaffold
        }
        val kinds = kindsIn(downloads)
        // The last one of a kind may have just been removed.
        val chosen = kind.takeIf { it in kinds } ?: DownloadKind.All
        val shown = selectDownloads(downloads, query, chosen, sort)
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                SearchField(query, { query = it }, {}, stringResource(R.string.library_search_downloads),
                    Modifier.weight(1f))
                val used = spaceUsed(downloads)
                if (used > 0) {
                    Text(stringResource(R.string.library_size_on_headset,
                        Formatter.formatShortFileSize(LocalContext.current, used)),
                        Modifier.testTag("ondevice-total"), style = UiSetTheme.typography.bodySmall,
                        color = UiSetTheme.colorScheme.background.content.secondary)
                }
            }
            SegmentedRow(kinds.map { kindTitle(it) }, selected = kinds.indexOf(chosen), onSelect = { kind = kinds[it] },
                modifier = Modifier.padding(horizontal = Layout.gutter, vertical = 8.dp), tag = "ondevice-kind")
            if (shown.isEmpty()) EmptyState(stringResource(R.string.library_no_matches))
            else MediaGrid(CARD) {
                items(shown, key = { it.key }) { entry ->
                    DownloadCard(app, entry, onMenu = { menu = entry.key }, onRemove = { removing = entry.key })
                }
            }
        }
    }

    downloads.firstOrNull { it.key == menu }?.let { entry ->
        DownloadMenu(app, entry, onDismiss = { menu = null }, onRemove = { removing = entry.key })
    }
    downloads.firstOrNull { it.key == removing }?.let { entry ->
        ConfirmDialog(
            title = stringResource(R.string.library_delete_download_title),
            message = stringResource(R.string.library_delete_download_message, entry.item.name),
            confirmLabel = stringResource(R.string.library_remove),
            onConfirm = {
                removing = null
                app.library.removeDownload(entry)
            },
            onDismiss = { removing = null },
            destructive = true,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DownloadCard(app: AppContext, entry: DownloadEntry, onMenu: () -> Unit, onRemove: () -> Unit) {
    val ready = entry.status == DownloadStatus.Ready
    val unfinished = entry.status == DownloadStatus.Queued || entry.status == DownloadStatus.Running
    Column(Modifier.width(CARD).testTag("ondevice-item"), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        PosterCard(entry.item.name, onClick = { if (ready) app.play(entry.item) else onMenu() },
            subtitle = subtitle(entry), progress = if (ready) resumeFraction(entry.item) else null,
            badges = itemBadges(entry.item), watched = entry.item.played, downloaded = ready, width = CARD,
            onLongClick = onMenu) {
            Artwork(app.library, entry.item, Modifier.fillMaxSize())
            if (entry.status == DownloadStatus.Running && entry.totalBytes > 0) {
                ProgressBar(entry.bytesDownloaded.toFloat() / entry.totalBytes,
                    Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(8.dp))
            }
        }
        if (entry.warnings.isNotEmpty()) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Regular.Warning, contentDescription = null, modifier = Modifier.size(20.dp),
                    tint = UiSetTheme.colorScheme.warning.content)
                Text(stringResource(R.string.common_may_not_play), style = UiSetTheme.typography.bodySmall)
            }
        }
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (entry.status == DownloadStatus.Failed) {
                LabelButton(label = stringResource(R.string.common_try_again),
                    onClick = { app.library.retryDownload(entry) }, modifier = Modifier.testTag("ondevice-retry"))
            }
            IconAction(if (unfinished) Icons.Regular.Close else Icons.Regular.Trash, onClick = onRemove,
                contentDescription = stringResource(
                    if (unfinished) R.string.common_cancel_download else R.string.common_remove_download),
                style = ButtonStyle.Secondary, modifier = Modifier.testTag("ondevice-remove"))
        }
    }
}

/** Which episode and how big once it is here; how it is getting on until then. */
@Composable
private fun subtitle(entry: DownloadEntry): String {
    if (entry.status != DownloadStatus.Ready) return downloadStatusText(entry)
    val item = entry.item
    val episode = if (item.type == ItemType.Episode && item.episodeNumber > 0) {
        stringResource(R.string.library_episode_code, item.seasonNumber.toString(), item.episodeNumber.toString())
    } else null
    val size = entry.bytesDownloaded.takeIf { it > 0 }?.let { Formatter.formatShortFileSize(LocalContext.current, it) }
    return listOfNotNull(episode, size).joinToString("  ·  ").ifEmpty { downloadStatusText(entry) }
}

@Composable
private fun DownloadMenu(app: AppContext, entry: DownloadEntry, onDismiss: () -> Unit, onRemove: () -> Unit) {
    val choices = buildList {
        when (entry.status) {
            DownloadStatus.Ready -> add(Choice("play", stringResource(R.string.common_play)))
            DownloadStatus.Failed -> add(Choice("retry", stringResource(R.string.common_retry_download)))
            else -> Unit
        }
        add(Choice("details", stringResource(R.string.library_details)))
        add(Choice("remove", stringResource(
            if (entry.status == DownloadStatus.Queued || entry.status == DownloadStatus.Running)
                R.string.common_cancel_download else R.string.common_remove_download)))
    }
    ChoiceDialog(
        title = entry.item.name,
        choices = choices,
        selected = null,
        onSelect = { key ->
            onDismiss()
            when (key) {
                "play" -> app.play(entry.item)
                "retry" -> app.library.retryDownload(entry)
                "details" -> app.navigation.push(pageFor(entry.item))
                "remove" -> onRemove()
            }
        },
        onDismiss = onDismiss,
    )
}

@Composable
private fun SortMenu(sort: DownloadSort, onSort: (DownloadSort) -> Unit) {
    val labels = listOf(
        DownloadSort.Recent to stringResource(R.string.library_sort_recent),
        DownloadSort.Title to stringResource(R.string.library_sort_title),
        DownloadSort.Size to stringResource(R.string.library_sort_size),
    )
    val items = labels.mapIndexed { index, (_, label) -> DropdownItem(label, index.toString()) }.toPersistentList()
    Dropdown(items = items, onItemSelected = { onSort(labels[it.key.toInt()].first) },
        modifier = Modifier.width(220.dp).testTag("ondevice-sort"),
        selectedItem = items.getOrNull(labels.indexOfFirst { it.first == sort }))
}

@Composable
private fun kindTitle(kind: DownloadKind): String = stringResource(when (kind) {
    DownloadKind.All -> R.string.library_all
    DownloadKind.Movies -> R.string.library_movies
    DownloadKind.Episodes -> R.string.library_episodes
    DownloadKind.Videos -> R.string.library_videos
})
