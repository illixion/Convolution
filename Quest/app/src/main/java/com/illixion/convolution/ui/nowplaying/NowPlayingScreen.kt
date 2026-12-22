package com.illixion.convolution.ui.nowplaying

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.MiniPlayerBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Scrubber
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import com.illixion.convolution.ui.components.IconAction
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** What is playing on this headset, with its transport. */
@Composable
fun NowPlayingRoute(app: AppContext) {
    val playing by NowPlaying.state.collectAsState()
    ScreenScaffold(stringResource(R.string.library_now_playing_title), tag = "nowplaying-screen") {
        val now = playing
        if (now == null) {
            EmptyState(stringResource(R.string.common_nothing_playing))
            return@ScreenScaffold
        }
        Column(Modifier.align(Alignment.TopCenter).padding(Layout.gutter).widthIn(max = 640.dp).fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(now.title, style = UiSetTheme.typography.headline)
            Scrubber(now.positionSeconds, now.durationSeconds, app.playback::seekTo, chapters = now.chapters)
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                IconAction(Icons.Regular.TenSecondsBackward, onClick = { app.playback.seekBy(-10) },
                    contentDescription = stringResource(R.string.common_seek_back), style = ButtonStyle.Secondary)
                // A paused title may have no picture to resume into, so Play opens its player.
                IconAction(if (now.paused) Icons.Regular.Play else Icons.Regular.Pause,
                    onClick = { if (now.paused) app.playback.showPlayer() else app.playback.togglePlayPause() },
                    contentDescription = stringResource(if (now.paused) R.string.common_play else R.string.common_pause),
                    modifier = Modifier.testTag("nowplaying-toggle"), style = ButtonStyle.Primary)
                IconAction(Icons.Regular.TenSecondsForward, onClick = { app.playback.seekBy(10) },
                    contentDescription = stringResource(R.string.common_seek_forward), style = ButtonStyle.Secondary)
            }
            LabelButton(label = stringResource(R.string.common_player), onClick = app.playback::showPlayer,
                style = ButtonStyle.Secondary, modifier = Modifier.testTag("nowplaying-player"))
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
