package com.illixion.convolution.ui.player

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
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
fun PlayerBanners(
    state: PlayerViewState,
    callbacks: PlayerCallbacks,
    modifier: Modifier = Modifier,
    otherwise: @Composable () -> Unit = {},
) {
    val notice = state.message
    val now = state.now
    val events = state.events
    when {
        notice != null -> {
            LaunchedEffect(notice.id) {
                delay(MESSAGE_MILLIS)
                callbacks.dismissMessage(notice.id)
            }
            Banner(stringResource(notice.text), modifier.testTag("player-message"),
                dismissLabel = stringResource(R.string.common_dismiss),
                onDismiss = { callbacks.dismissMessage(notice.id) })
        }
        now != null && (now.proposal != null || stepDownToSay(events, state.dismissedStep.value) != null) ->
            QualityBanner(events, now.proposal, onAccept = callbacks.playback::acceptQualityProposal,
                onReject = callbacks.playback::dismissQualityProposal,
                onRestore = { quality: StreamQuality -> callbacks.playback.selectQuality(quality) },
                modifier = modifier, dismissedAt = state.dismissedStep)
        else -> otherwise()
    }
}
