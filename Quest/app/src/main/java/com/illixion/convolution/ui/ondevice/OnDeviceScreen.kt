package com.illixion.convolution.ui.ondevice

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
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
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.downloadStatusText
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** What can be played without a server. */
@Composable
fun OnDeviceRoute(app: AppContext) {
    val downloads by app.library.downloads.collectAsState()
    ScreenScaffold(stringResource(R.string.library_on_device_title), tag = "ondevice-screen") {
        if (downloads.isEmpty()) {
            EmptyState(stringResource(R.string.library_no_downloads))
        } else {
            LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp),
                contentPadding = PaddingValues(horizontal = Layout.gutter, vertical = 8.dp)) {
                items(downloads, key = { it.scope + "/" + it.item.id }) { DownloadRow(app, it) }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun DownloadRow(app: AppContext, entry: DownloadEntry, modifier: Modifier = Modifier) {
    Surface(modifier.fillMaxWidth().testTag("ondevice-item"), shape = RoundedCornerShape(16.dp),
        colors = panelColors(),
        onClick = { app.navigation.push(Page.Detail(entry.item.id)) }) {
        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(16.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Artwork(app.library, entry.item, Modifier.width(70.dp).height(100.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(entry.item.name, style = UiSetTheme.typography.label, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                Text(downloadStatusText(entry), style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.surface.content.secondary)
                if (entry.status == DownloadStatus.Running && entry.totalBytes > 0) {
                    ProgressBar(entry.bytesDownloaded.toFloat() / entry.totalBytes, Modifier.fillMaxWidth())
                }
                if (entry.warnings.isNotEmpty()) {
                    Text(stringResource(R.string.common_may_not_play), style = UiSetTheme.typography.bodySmall,
                        color = UiSetTheme.colorScheme.warning.content)
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (entry.status == DownloadStatus.Ready) LabelButton(label = stringResource(R.string.common_play),
                        onClick = { app.play(entry.item) })
                    if (entry.status == DownloadStatus.Failed) LabelButton(
                        label = stringResource(R.string.common_retry_download),
                        onClick = { app.library.retryDownload(entry) })
                    LabelButton(
                        label = stringResource(
                            if (entry.status == DownloadStatus.Queued || entry.status == DownloadStatus.Running)
                                R.string.common_cancel_download else R.string.common_remove_download),
                        style = ButtonStyle.Secondary, onClick = { app.library.removeDownload(entry) })
                }
            }
        }
    }
}
