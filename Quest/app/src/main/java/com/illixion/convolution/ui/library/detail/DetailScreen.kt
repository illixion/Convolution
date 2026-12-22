package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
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
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.clock
import com.illixion.convolution.ui.components.downloadStatusText
import com.illixion.convolution.ui.components.metadataLine
import com.illixion.convolution.ui.components.qualityText
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.PlayChoice
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** A movie, episode or video. */
@Composable
fun DetailRoute(app: AppContext, itemId: String) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    val offline = auth !is AuthState.SignedIn
    LaunchedEffect(itemId, offline) { if (!offline) app.library.openDetail(itemId) }
    val download = downloads.firstOrNull { it.item.id == itemId }
    val detail = state.details[itemId]
    val item = detail?.item ?: state.find(itemId) ?: download?.item

    ScreenScaffold(item?.name.orEmpty(), tag = "detail-screen", onBack = { app.navigation.back() }) {
        if (item == null) {
            val error = detail?.error
            if (error == null) LoadingSkeleton(Modifier.padding(Layout.gutter))
            else ErrorRow(error.message, stringResource(R.string.common_try_again),
                { app.library.openDetail(itemId) }, Modifier.padding(horizontal = Layout.gutter))
        } else {
            DetailContent(app, item, download, state.preparingItemId != null, offline)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DetailContent(app: AppContext, item: LibraryItem, download: DownloadEntry?, busy: Boolean, offline: Boolean) {
    var choosingQuality by rememberSaveable { mutableStateOf(false) }
    val resume = item.resumeSeconds?.takeIf { it > 30.0 }
    val secondary = UiSetTheme.colorScheme.background.content.secondary
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Layout.gutter)
        .padding(bottom = 24.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            Artwork(app.library, item, Modifier.width(180.dp).height(270.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(metadataLine(item), style = UiSetTheme.typography.label)
                Text(item.overview.ifBlank { stringResource(R.string.detail_no_description) },
                    style = UiSetTheme.typography.body, color = secondary)
                // Offline there's nothing to play until the server is back, unless it's here.
                if (!offline || download?.status == DownloadStatus.Ready) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        LabelButton(label = stringResource(if (resume != null) R.string.detail_resume else R.string.detail_play),
                            enabled = !busy, onClick = { app.play(item) }, modifier = Modifier.testTag("detail-play"))
                        if (!offline) LabelButton(label = stringResource(R.string.detail_original_quality), enabled = !busy,
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("detail-original"),
                            onClick = { app.play(item, PlayChoice(quality = StreamQuality.Original)) })
                        if (!offline) LabelButton(label = stringResource(R.string.detail_more_options), enabled = !busy,
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("detail-options"),
                            onClick = { choosingQuality = true })
                    }
                }
                if (!offline) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        LabelButton(label = stringResource(
                            if (item.favorite) R.string.detail_remove_favorite else R.string.detail_favorite),
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("detail-favorite"),
                            onClick = { app.library.setFavorite(item, !item.favorite) })
                        LabelButton(label = stringResource(
                            if (item.played) R.string.detail_mark_unwatched else R.string.detail_mark_watched),
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("detail-watched"),
                            onClick = { app.library.setPlayed(item, !item.played) })
                    }
                }
                if (download != null) {
                    Text(downloadStatusText(download), color = secondary, style = UiSetTheme.typography.bodySmall)
                    if (download.warnings.isNotEmpty()) Text(stringResource(R.string.common_may_not_play),
                        color = UiSetTheme.colorScheme.warning.content, style = UiSetTheme.typography.bodySmall)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (download.status == DownloadStatus.Failed) LabelButton(
                            label = stringResource(R.string.common_retry_download), style = ButtonStyle.Secondary,
                            onClick = { app.library.retryDownload(download) })
                        LabelButton(label = stringResource(
                            if (download.status == DownloadStatus.Queued || download.status == DownloadStatus.Running)
                                R.string.common_cancel_download else R.string.common_remove_download),
                            style = ButtonStyle.Secondary, onClick = { app.library.removeDownload(download) })
                    }
                } else if (item.canDownload && !offline) {
                    LabelButton(label = stringResource(R.string.detail_download), enabled = !busy,
                        style = ButtonStyle.Secondary, modifier = Modifier.testTag("detail-download"),
                        onClick = { app.library.download(item) })
                }
                if (resume != null) Text(stringResource(R.string.detail_resume_at, clock(resume)), color = secondary,
                    style = UiSetTheme.typography.bodySmall)
                if (item.stereo != "Mono") Text(stringResource(R.string.detail_stereoscopic, item.stereo),
                    style = UiSetTheme.typography.bodySmall)
            }
        }
    }
    if (choosingQuality) {
        val choices = StreamQuality.entries.map { Choice(it.wire, qualityText(it)) }
        ChoiceDialog(stringResource(R.string.detail_quality_title), choices, app.library.settings.value.quality.wire,
            onSelect = { choosingQuality = false; app.play(item, PlayChoice(quality = StreamQuality.of(it))) },
            onDismiss = { choosingQuality = false })
    }
}
