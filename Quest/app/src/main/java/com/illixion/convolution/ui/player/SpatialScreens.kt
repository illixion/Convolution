package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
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
import com.illixion.convolution.ui.components.SidePanelBody
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.theme.opaqueBase
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/*
 * The spatial player's panels. The picture has its own panel; these are the
 * same pieces the window player lays over it, each on a panel of its own.
 */

/** Below the picture: what is playing and the transport, or why it stopped. */
@Composable
fun SpatialControls(state: PlayerViewState, callbacks: PlayerCallbacks, presentation: PresentationActions) {
    val shape = RoundedCornerShape(24.dp)
    Surface(Modifier.fillMaxSize().opaqueBase(shape).testTag("spatial-controls"), colors = panelColors(),
        shape = shape) {
        val error = state.error
        if (error != null) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                PlaybackErrorCard(error, state.now, Modifier, callbacks.playback::retry,
                    callbacks.playback::convertOnServer, presentation.close)
            }
        } else {
            Column(Modifier.fillMaxSize().padding(horizontal = 16.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.weight(1f)) {
                        PlayerBanners(state, callbacks, Modifier.widthIn(max = 560.dp)) {
                            Text(state.title, style = UiSetTheme.typography.title, maxLines = 1,
                                overflow = TextOverflow.Ellipsis)
                        }
                    }
                    state.skip?.let {
                        LabelButton(label = skipLabel(it.kind), onClick = callbacks.playback::skipSegment,
                            modifier = Modifier.testTag("player-skip"))
                    }
                    LabelButton(label = stringResource(R.string.player_window), style = ButtonStyle.Secondary,
                        onClick = presentation.switchMode, modifier = Modifier.testTag("player-mode"),
                        enabled = state.packing == 0 || WindowStereo.supported())
                    LabelButton(label = stringResource(R.string.player_recenter), style = ButtonStyle.Secondary,
                        onClick = { presentation.recenter?.invoke() }, modifier = Modifier.testTag("player-recenter"))
                    LabelButton(label = stringResource(R.string.player_library), style = ButtonStyle.Secondary,
                        onClick = presentation.leave, modifier = Modifier.testTag("player-library"))
                }
                PlayerTransport(state, callbacks, presentation)
            }
        }
    }
}

/** To the right of the controls: the open picker, else the Up Next offer. */
@Composable
fun SpatialSide(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val panel = state.panel
    val card = state.upNext
    if (panel != null) {
        SidePanelBody(panelTitle(panel), callbacks::closePanel, Modifier.fillMaxSize()) {
            PlayerPanelContent(panel, state, callbacks)
        }
    } else if (card != null) {
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomStart) {
            UpNextView(card, callbacks::playNext, callbacks::cancelUpNext)
        }
    }
}

/** Over the picture: captions, and what the picture is waiting for. Nothing here is pressed. */
@Composable
fun SpatialOverlay(state: PlayerViewState, controller: PlayerController) {
    Box(Modifier.fillMaxSize().padding(8.dp)) {
        Captions(controller.session, state.settings.subtitleSize)
        if (state.error == null && (state.opening || state.buffering)) {
            LoadingMark(state.opening, Modifier.align(Alignment.Center))
        }
        PreparingAi3dCard(state, Modifier.align(Alignment.TopCenter))
    }
}

/** At the picture's top edge: the route and what is being shown. */
@Composable
fun SpatialChip(state: PlayerViewState, callbacks: PlayerCallbacks) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.BottomEnd) { InfoChip(state, callbacks) }
}
