package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.R
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.ui.components.Scrubber
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.components.speedLabel
import com.illixion.convolution.ui.contracts.PLAYBACK_SPEEDS
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import org.json.JSONObject

/** The transport, in the window player and on the spatial player's panel. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlayerControls(session: PlaybackSession, spatial: Boolean, switchMode: () -> Unit, leave: () -> Unit) {
    var position by remember { mutableDoubleStateOf(session.position()) }
    var duration by remember { mutableDoubleStateOf(session.duration()) }
    var paused by remember { mutableStateOf(session.paused()) }
    var skip by remember { mutableStateOf<JSONObject?>(session.skipSuggestion()) }
    var speed by remember { mutableFloatStateOf(session.speed()) }
    var choosingSpeed by remember { mutableStateOf(false) }
    val playing by NowPlaying.state.collectAsState()
    LaunchedEffect(session) {
        while (true) {
            position = session.position()
            duration = session.duration()
            paused = session.paused()
            skip = session.skipSuggestion()
            speed = session.speed()
            delay(200)
        }
    }
    Surface(Modifier.testTag("player-controls"), colors = panelColors(),
        shape = RoundedCornerShape(20.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val title = @Composable { Text(session.title(), style = UiSetTheme.typography.title, maxLines = 1) }
            // In a window the banners lie over the picture; in the spatial player only this panel can be pressed.
            if (spatial) PlayerBanners(session, otherwise = title) else title()
            if (duration > 0) Scrubber(position, duration, session::seekTo, chapters = playing?.chapters.orEmpty())
            FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LabelButton(label = stringResource(R.string.common_seek_back), style = ButtonStyle.Secondary,
                    onClick = { session.seekVideo(-10) })
                LabelButton(label = stringResource(if (paused) R.string.common_play else R.string.common_pause),
                    modifier = Modifier.testTag("player-toggle"), onClick = { session.toggleVideo() })
                LabelButton(label = stringResource(R.string.common_seek_forward), style = ButtonStyle.Secondary,
                    onClick = { session.seekVideo(10) })
                skip?.let { suggestion ->
                    LabelButton(label = suggestion.optString("title", stringResource(R.string.player_skip_segment)),
                        onClick = { session.skipSegment() })
                }
                Box {
                    LabelButton(label = speedLabel(speed), style = ButtonStyle.Secondary,
                        modifier = Modifier.testTag("player-speed"), onClick = { choosingSpeed = true })
                    DropdownMenu(expanded = choosingSpeed, onDismissRequest = { choosingSpeed = false }) {
                        PLAYBACK_SPEEDS.forEach { choice ->
                            DropdownMenuItem(
                                text = { Text(if (choice == 1f) stringResource(R.string.common_speed_normal)
                                    else speedLabel(choice)) },
                                leadingIcon = { if (choice == speed) Text("✓") },
                                onClick = { choosingSpeed = false; session.setSpeed(choice); speed = choice })
                        }
                    }
                }
                LabelButton(label = stringResource(if (spatial) R.string.player_window else R.string.player_spatial),
                    style = ButtonStyle.Secondary, onClick = switchMode, modifier = Modifier.testTag("player-mode"),
                    enabled = !spatial || session.packing() == 0 || WindowStereo.supported())
                LabelButton(label = stringResource(R.string.player_library), style = ButtonStyle.Secondary,
                    onClick = leave, modifier = Modifier.testTag("player-library"))
            }
        }
    }
}
