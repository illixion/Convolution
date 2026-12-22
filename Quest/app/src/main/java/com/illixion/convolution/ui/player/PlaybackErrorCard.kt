package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.PlaybackError
import com.illixion.convolution.data.PlaybackErrorKind
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.opaqueBase
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** A stopped title says why and waits: nothing is converted or closed unasked. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlaybackErrorCard(error: PlaybackError, modifier: Modifier, retry: () -> Unit, convert: () -> Unit,
                      close: () -> Unit) {
    val shape = RoundedCornerShape(20.dp)
    Surface(modifier.padding(24.dp).opaqueBase(shape).testTag("player-error"), colors = panelColors(), shape = shape) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(when (error.kind) {
                PlaybackErrorKind.Network -> R.string.player_error_network
                PlaybackErrorKind.Container -> R.string.player_error_container
                PlaybackErrorKind.AudioDecoder -> R.string.player_error_audio
                PlaybackErrorKind.VideoDecoder -> R.string.player_error_video
                PlaybackErrorKind.Other -> R.string.player_error_other
            }), style = UiSetTheme.typography.label)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LabelButton(label = stringResource(R.string.common_try_again), onClick = retry)
                if (error.canConvert) LabelButton(label = stringResource(R.string.player_convert),
                    style = ButtonStyle.Secondary, onClick = convert)
                LabelButton(label = stringResource(R.string.common_close), style = ButtonStyle.Secondary,
                    onClick = close)
            }
        }
    }
}
