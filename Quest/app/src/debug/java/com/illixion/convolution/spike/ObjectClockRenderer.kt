package com.illixion.convolution.spike

import androidx.media3.common.PlaybackParameters
import androidx.media3.exoplayer.MediaClock
import androidx.media3.exoplayer.NoSampleRenderer

/**
 * Makes the object audio ExoPlayer's clock: the player paces video to what the
 * AAudio stream has presented, and its start, stop and seek drive the engine.
 */
class ObjectClockRenderer(private val engine: Long) : NoSampleRenderer(), MediaClock {
    private var offsetUs = 0L
    /** Renderer time of media time 0, fixed at each position reset; loops keep counting up from it. */
    private var baseUs = 0L
    private var lastUs = 0L

    override fun getName() = "ObjectAudioClock"
    override fun getMediaClock(): MediaClock = this
    override fun isReady() = true
    // Media3 1.5.1 marks a sample-less renderer's stream final at every period
    // transition and holds the next period back until it reports ended, so a
    // renderer that never ends would stall the first loop.
    override fun isEnded() = isCurrentStreamFinal
    override fun render(positionUs: Long, elapsedRealtimeUs: Long) {}

    override fun onRendererOffsetChanged(offsetUs: Long) { this.offsetUs = offsetUs }

    // ExoPlayer disables and re-enables a renderer without samples at every
    // period transition, so a reset is what each loop looks like. Only one that
    // is not the loop going round moves the engine. Play and pause follow the
    // player's isPlaying instead, which stays true across the transition.
    override fun onPositionReset(positionUs: Long, joining: Boolean) {
        val wanted = positionUs - offsetUs
        val heard = SpikeNative.mediaUsAt(engine, System.nanoTime())
        val turns = loopTurns(heard, wanted, SpikeClip.CLIP_SECONDS * 1_000_000)
        if (turns == null) {
            baseUs = offsetUs
            SpikeNative.seek(engine, wanted)
            lastUs = positionUs
        } else {
            baseUs = offsetUs - turns * SpikeClip.CLIP_SECONDS * 1_000_000
            lastUs = positionUs
        }
    }

    override fun getPositionUs(): Long {
        lastUs = maxOf(lastUs, baseUs + SpikeNative.mediaUsAt(engine, System.nanoTime()))
        return lastUs
    }

    override fun setPlaybackParameters(playbackParameters: PlaybackParameters) {}
    override fun getPlaybackParameters(): PlaybackParameters = PlaybackParameters.DEFAULT
}
