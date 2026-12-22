package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.data.PlaybackError
import com.illixion.convolution.data.PlaybackErrorKind
import com.illixion.convolution.ui.components.codecText
import com.illixion.convolution.ui.components.rangeText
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
fun PlaybackErrorCard(error: PlaybackError, now: NowPlayingState?, modifier: Modifier, retry: () -> Unit,
                      convert: () -> Unit, close: () -> Unit) {
    val shape = RoundedCornerShape(20.dp)
    Surface(modifier.padding(24.dp).widthIn(max = 560.dp).opaqueBase(shape).testTag("player-error"),
        colors = panelColors(), shape = shape) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(when (error.kind) {
                PlaybackErrorKind.Network -> R.string.player_error_network
                PlaybackErrorKind.Container -> R.string.player_error_container
                PlaybackErrorKind.AudioDecoder -> R.string.player_error_audio
                PlaybackErrorKind.VideoDecoder -> R.string.player_error_video
                PlaybackErrorKind.Other -> R.string.player_error_other
            }), style = UiSetTheme.typography.label)
            failedFormat(error, now)?.let {
                Text(it, style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.background.content.secondary,
                    modifier = Modifier.testTag("player-error-format"))
            }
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

/** The format that couldn't be decoded, named; nothing for a network failure. */
@Composable
private fun failedFormat(error: PlaybackError, now: NowPlayingState?): String? {
    val stream = now?.stream ?: return null
    return when (error.kind) {
        PlaybackErrorKind.VideoDecoder, PlaybackErrorKind.Container -> stream.video?.let {
            listOf(codecText(it.codec), "${it.width}×${it.height}",
                stringResource(R.string.player_bit_depth, it.bitDepth.toString()), rangeText(it.range))
                .filter(String::isNotEmpty).joinToString(" · ")
        }
        PlaybackErrorKind.AudioDecoder -> stream.audio?.let { soundText(it.codec, it.channels) }
        PlaybackErrorKind.Network, PlaybackErrorKind.Other -> null
    }?.let { stringResource(R.string.player_error_format, it) }
}
