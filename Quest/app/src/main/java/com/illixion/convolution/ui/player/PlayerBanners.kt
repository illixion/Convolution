package com.illixion.convolution.ui.player

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.R
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.data.PlayerMessages
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.QualityBanner
import com.illixion.convolution.ui.components.stepDownToSay
import kotlinx.coroutines.delay

private const val MESSAGE_MILLIS = 6000L

/**
 * What the player has to say about its stream, one banner at a time: a passing
 * notice first, then a proposed or forced change in quality. [otherwise] takes
 * the space when there is nothing to say.
 */
@Composable
fun PlayerBanners(session: PlaybackSession, modifier: Modifier = Modifier, otherwise: @Composable () -> Unit = {}) {
    val playing by NowPlaying.state.collectAsState()
    val message by PlayerMessages.state.collectAsState()
    val dismissedStep = rememberSaveable { mutableStateOf(0L) }
    val notice = message
    val now = playing
    when {
        notice != null -> {
            LaunchedEffect(notice.id) {
                delay(MESSAGE_MILLIS)
                PlayerMessages.dismiss(notice.id)
            }
            Banner(stringResource(notice.text), modifier.testTag("player-message"),
                dismissLabel = stringResource(R.string.common_dismiss), onDismiss = { PlayerMessages.dismiss(notice.id) })
        }
        now != null && (now.proposal != null || stepDownToSay(now.events, dismissedStep.value) != null) ->
            QualityBanner(now.events, now.proposal, onAccept = session::acceptProposal,
                onReject = session::dismissProposal,
                onRestore = { quality: StreamQuality -> session.selectQuality(quality.wire) },
                modifier = modifier, dismissedAt = dismissedStep)
        else -> otherwise()
    }
}
