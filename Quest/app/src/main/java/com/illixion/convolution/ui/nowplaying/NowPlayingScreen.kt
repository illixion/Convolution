package com.illixion.convolution.ui.nowplaying

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.MiniPlayerBar
import com.illixion.convolution.ui.components.PlaybackInfoChip
import com.illixion.convolution.ui.components.PlaybackInfoPanel
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Scrubber
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.PlaybackInfoUi
import com.illixion.convolution.ui.library.cardLine
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** What is playing on this headset, with its transport. */
@Composable
fun NowPlayingRoute(app: AppContext) {
    val playing by NowPlaying.state.collectAsState()
    val library by app.library.library.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    var info by rememberSaveable { mutableStateOf(false) }
    val now = playing

    // The picture and facts come from the library; a title it has not listed is fetched.
    val listed = now?.let { library.find(it.itemId) }
    LaunchedEffect(now?.itemId) {
        if (now != null && listed == null) app.library.openDetail(now.itemId)
    }

    ScreenScaffold(stringResource(R.string.library_now_playing_title), tag = "nowplaying-screen") {
        if (now == null) {
            EmptyState(stringResource(R.string.common_nothing_playing))
            return@ScreenScaffold
        }
        val item = listed ?: downloads.firstOrNull { it.item.id == now.itemId }?.item
            ?: LibraryItem(id = now.itemId, name = now.title, type = ItemType.Other)
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val wide = maxWidth >= 640.dp
            val still = item.type == ItemType.Episode
            val art: @Composable (Dp) -> Unit = { width ->
                Artwork(app.library, item, Modifier.width(width).aspectRatio(if (still) 16f / 9f else 2f / 3f))
            }
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(Layout.gutter),
                horizontalAlignment = Alignment.CenterHorizontally) {
                if (wide) {
                    Row(Modifier.widthIn(max = 920.dp).fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(32.dp)) {
                        art(if (still) 320.dp else 220.dp)
                        Transport(app, now, item, { info = true }, Modifier.weight(1f))
                    }
                } else {
                    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally) {
                        art(if (still) 280.dp else 140.dp)
                        Transport(app, now, item, { info = true }, Modifier.fillMaxWidth())
                    }
                }
            }
        }
    }
    if (info && now != null) {
        // Back closes the panel; on a top-level page it would otherwise leave the app.
        BackHandler { info = false }
        SidePanel("nowplaying-info", stringResource(R.string.common_info_title), onClose = { info = false }) {
            PlaybackInfoPanel(PlaybackInfoUi.of(now))
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Transport(app: AppContext, now: NowPlayingState, item: LibraryItem, onInfo: () -> Unit,
                      modifier: Modifier) {
    Column(modifier, verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Text(now.title, style = UiSetTheme.typography.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
        val line = cardLine(item)
        if (line.isNotEmpty()) {
            Text(line, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.background.content.secondary)
        }
        PlaybackInfoChip(PlaybackInfoUi.of(now), onClick = onInfo)
        // The player says why and offers what it can; Show player is below.
        if (now.error != null) Banner(stringResource(R.string.library_playback_stopped))
        Scrubber(now.positionSeconds, now.durationSeconds, app.playback::seekTo, chapters = now.chapters)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically) {
            IconAction(Icons.Regular.TenSecondsBackward, onClick = { app.playback.seekBy(-10) },
                contentDescription = stringResource(R.string.common_seek_back), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("nowplaying-back"))
            // A paused title may have no picture to resume into, so Play opens its player.
            IconAction(if (now.paused) Icons.Regular.Play else Icons.Regular.Pause,
                onClick = { if (now.paused) app.playback.showPlayer() else app.playback.togglePlayPause() },
                contentDescription = stringResource(if (now.paused) R.string.common_play else R.string.common_pause),
                modifier = Modifier.testTag("nowplaying-toggle"), style = ButtonStyle.Primary)
            IconAction(Icons.Regular.TenSecondsForward, onClick = { app.playback.seekBy(10) },
                contentDescription = stringResource(R.string.common_seek_forward), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("nowplaying-forward"))
            if (now.buffering) Spinner()
        }
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            LabelButton(label = stringResource(R.string.library_show_player), onClick = app.playback::showPlayer,
                modifier = Modifier.testTag("nowplaying-player"))
            LabelButton(label = stringResource(R.string.library_move_to_spatial),
                onClick = app.playback::showSpatialPlayer, style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("nowplaying-spatial"))
            LabelButton(label = stringResource(R.string.library_stop), onClick = app.playback::stop,
                style = ButtonStyle.Secondary, modifier = Modifier.testTag("nowplaying-stop"))
        }
    }
}

/** The bar under every page while something plays. */
@Composable
fun MiniPlayer(app: AppContext) {
    val playing by NowPlaying.state.collectAsState()
    val now = playing ?: return
    MiniPlayerBar(now.title, now.positionSeconds, now.durationSeconds, now.paused,
        onToggle = { if (now.paused) app.playback.showPlayer() else app.playback.togglePlayPause() },
        onOpen = app.playback::showPlayer,
        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
}
