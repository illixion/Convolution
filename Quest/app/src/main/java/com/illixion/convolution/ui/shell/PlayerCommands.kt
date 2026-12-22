package com.illixion.convolution.ui.shell

import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.contracts.PlayerActions

/** [PlayerActions] over the one PlaybackSession. [show] and [showSpatial] are the host's ways to open its players. */
class SessionPlayerActions(private val show: () -> Unit, private val showSpatial: () -> Unit = {}) : PlayerActions {
    private val session get() = PlaybackSession.current()

    override fun setPlaying(playing: Boolean) { session?.setPlaying(playing) }
    override fun togglePlayPause() { session?.toggleVideo() }
    override fun seekTo(seconds: Double) { session?.seekTo(seconds) }
    override fun seekBy(seconds: Int) { session?.seekVideo(seconds) }
    override fun setSpeed(speed: Float) { session?.setSpeed(speed) }
    override fun selectAudio(index: Int) { session?.selectAudio(index) }
    override fun selectAudioFormat(format: AudioFormat) { session?.selectAudioFormat(format.wire) }
    override fun selectSubtitle(index: Int) { session?.selectSubtitle(index) }
    override fun selectQuality(quality: StreamQuality) { session?.selectQuality(quality.wire) }
    override fun acceptQualityProposal() { session?.acceptProposal() }
    override fun dismissQualityProposal() { session?.dismissProposal() }
    override fun skipSegment() { session?.skipSegment() }
    override fun retry() { session?.retry() }
    override fun convertOnServer() { session?.convertOnServer() }
    override fun stop() { session?.close() }
    override fun showPlayer() { if (session != null) show() }
    override fun showSpatialPlayer() { if (session != null) showSpatial() }
}
