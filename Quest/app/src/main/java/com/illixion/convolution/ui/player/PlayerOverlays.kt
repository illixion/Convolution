package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AI3DState
import com.illixion.convolution.ui.components.PlaybackInfoChip
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.ai3dStepText
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.PlaybackInfoUi
import com.illixion.convolution.ui.contracts.ai3dUi
import com.illixion.convolution.ui.theme.opaqueBase
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** The route and what is being shown, at the top of a player; opens the whole story. */
@Composable
fun InfoChip(state: PlayerViewState, callbacks: PlayerCallbacks, modifier: Modifier = Modifier) {
    val now = state.now ?: return
    val stream = now.stream
    if (!showChip(state.settings.playbackInfo, now.severity, stream.method, stream.notes)) return
    val info = PlaybackInfoUi.of(now)
    PlaybackInfoChip(info, { callbacks.open(PlayerPanel.Info) }, modifier,
        lines = chipLines(info, chipFacts(now, state.decoded, state.info)))
}

/** The title is coming, or has run out of data. */
@Composable
fun LoadingMark(opening: Boolean, modifier: Modifier = Modifier) {
    Column(modifier.testTag(if (opening) "player-opening" else "player-buffering"),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Spinner()
        if (opening) Text(stringResource(R.string.player_opening), style = UiSetTheme.typography.label)
    }
}

/** Depth is on its way; the picture stays 2D and playing until it arrives. */
@Composable
fun PreparingAi3dCard(state: PlayerViewState, modifier: Modifier = Modifier) {
    val preparing = state.now?.ai3d as? AI3DState.Preparing ?: return
    val step = (ai3dUi(preparing, wanted = true).state as? Ai3dState.Preparing)?.step ?: return
    val shape = RoundedCornerShape(16.dp)
    Surface(modifier.opaqueBase(shape).testTag("player-ai3d-preparing"), colors = panelColors(), shape = shape) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Spinner()
            Text(ai3dStepText(step), style = UiSetTheme.typography.body)
        }
    }
}

/** Offers the next episode at the credits, counting down while autoplay is on. */
@Composable
fun UpNextView(card: UpNextCard, onPlay: () -> Unit, onCancel: () -> Unit, modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(20.dp)
    val item = card.item
    Surface(modifier.widthIn(max = 360.dp).opaqueBase(shape).testTag("player-up-next"), colors = panelColors(),
        shape = shape) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.player_up_next), style = UiSetTheme.typography.bodySmallStrong)
            Text(stringResource(R.string.player_episode_label, item.seasonNumber.toString(),
                item.episodeNumber.toString(), item.name), style = UiSetTheme.typography.label, maxLines = 2,
                overflow = TextOverflow.Ellipsis)
            card.seconds?.let {
                Text(stringResource(R.string.player_up_next_in, it.toString()),
                    style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.background.content.secondary)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                LabelButton(label = stringResource(R.string.player_play_now), onClick = onPlay,
                    modifier = Modifier.testTag("up-next-play"))
                LabelButton(label = stringResource(R.string.common_cancel), onClick = onCancel,
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("up-next-cancel"))
            }
        }
    }
}
