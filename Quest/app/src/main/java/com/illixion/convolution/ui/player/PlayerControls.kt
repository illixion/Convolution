package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.Ai3dControl
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.Scrubber
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.components.speedLabel
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.contracts.ai3dUi
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.icons.Icons

/** What the presentation itself does: swap itself, leave, close; recentre in the spatial player. */
class PresentationActions(
    val switchMode: () -> Unit,
    /** Back to the app window; the title keeps its place. */
    val leave: () -> Unit,
    /** Ends playback. */
    val close: () -> Unit,
    /** Only the spatial player has panels to put back in front. */
    val recenter: (() -> Unit)? = null,
)

/**
 * Scrubber and buttons: over the picture in a window, on the panel below it in
 * the spatial player. After an error nothing offers to pause what has stopped:
 * the middle button tries again, the rest waits.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlayerTransport(
    state: PlayerViewState,
    callbacks: PlayerCallbacks,
    presentation: PresentationActions,
    modifier: Modifier = Modifier,
) {
    val now = state.now
    val failed = state.error != null
    val spatial = presentation.recenter != null
    Column(modifier.fillMaxWidth().testTag("player-controls"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (state.durationSeconds > 0) {
            Scrubber(state.positionSeconds, state.durationSeconds, callbacks.playback::seekTo,
                chapters = now?.chapters.orEmpty(), enabled = !failed)
        }
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val big = Modifier.size(Layout.primaryTarget)
                IconAction(Icons.Regular.PlayPrev, stringResource(R.string.player_previous), callbacks::previous,
                    big.testTag("player-previous"), ButtonStyle.Secondary, enabled = !failed)
                IconAction(Icons.Regular.TenSecondsBackward, stringResource(R.string.common_seek_back),
                    { callbacks.playback.seekBy(-10) }, big.testTag("player-back10"), ButtonStyle.Secondary,
                    enabled = !failed)
                when {
                    failed -> IconAction(Icons.Regular.Refresh, stringResource(R.string.common_try_again),
                        callbacks.playback::retry, big.testTag("player-toggle"), ButtonStyle.Primary)
                    else -> IconAction(if (state.paused) Icons.Regular.Play else Icons.Regular.Pause,
                        stringResource(if (state.paused) R.string.common_play else R.string.common_pause),
                        callbacks.playback::togglePlayPause, big.testTag("player-toggle"), ButtonStyle.Primary)
                }
                IconAction(Icons.Regular.TenSecondsForward, stringResource(R.string.common_seek_forward),
                    { callbacks.playback.seekBy(10) }, big.testTag("player-forward10"), ButtonStyle.Secondary,
                    enabled = !failed)
                IconAction(Icons.Regular.PlayNext, stringResource(R.string.player_next), callbacks::next,
                    big.testTag("player-next"), ButtonStyle.Secondary, enabled = !failed && state.hasNext)
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                val small = Modifier.size(Layout.minTarget).align(Alignment.CenterVertically)
                IconAction(Icons.Regular.VolumeOn, stringResource(R.string.common_audio),
                    { callbacks.open(PlayerPanel.Audio) }, small.testTag("player-audio"), ButtonStyle.Secondary,
                    enabled = !failed && now?.audioTracks?.isNotEmpty() == true)
                IconAction(Icons.Regular.ClosedCaptioning, stringResource(R.string.common_subtitles),
                    { callbacks.open(PlayerPanel.Subtitles) }, small.testTag("player-subtitles"),
                    ButtonStyle.Secondary, enabled = !failed && now != null)
                LabelButton(label = qualityButtonText(now), style = ButtonStyle.Secondary,
                    modifier = Modifier.align(Alignment.CenterVertically).testTag("player-quality"),
                    enabled = !failed && now != null && !now.offline, onClick = { callbacks.open(PlayerPanel.Quality) })
                ViewModeControl(state, Modifier.align(Alignment.CenterVertically))
                LabelButton(label = speedLabel(state.speed), style = ButtonStyle.Secondary,
                    modifier = Modifier.align(Alignment.CenterVertically).testTag("player-speed"),
                    enabled = !failed, onClick = { callbacks.open(PlayerPanel.Speed) })
                if (!spatial) {
                    IconAction(Icons.Regular.Environment, stringResource(R.string.player_spatial),
                        presentation.switchMode, small.testTag("player-mode"), ButtonStyle.Secondary)
                }
                IconAction(Icons.Regular.MoreHorizontal, stringResource(R.string.player_more),
                    { callbacks.open(PlayerPanel.More) }, small.testTag("player-more"), ButtonStyle.Secondary)
            }
        }
    }
}

/**
 * 2D | AI 3D, or 2D | 3D for a stereo source. A packed source is shown in 3D
 * and can't yet be flattened, so 3D stays selected and says so.
 */
@Composable
private fun ViewModeControl(state: PlayerViewState, modifier: Modifier) {
    if (state.packing != 0) {
        Ai3dControl(Ai3dUi(wanted = true, state = Ai3dState.Unavailable(Ai3dReason.AlreadyStereo)), onSelect = {},
            modifier = modifier, stereoSource = true, twoDEnabled = false,
            note = stringResource(R.string.player_3d_no_2d))
    } else {
        val ai3d = state.now?.let { ai3dUi(it.ai3d, wanted = false) }
            ?: Ai3dUi(wanted = false, state = Ai3dState.Unavailable(Ai3dReason.NotYetForVideo))
        // Video AI 3D has no command yet; the control only reports why.
        Ai3dControl(ai3d, onSelect = {}, modifier = modifier)
    }
}
