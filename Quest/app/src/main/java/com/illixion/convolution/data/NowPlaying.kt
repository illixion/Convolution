package com.illixion.convolution.data

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.json.JsonObject

/** The live player, as a snapshot. Commands go to PlaybackSession.current(). */
data class NowPlayingState(
    val itemId: String,
    val title: String,
    val offline: Boolean,
    val stereo: String,
    val positionSeconds: Double,
    val durationSeconds: Double,
    val paused: Boolean,
    val buffering: Boolean,
    val speed: Float,
    val quality: StreamQuality,
    val autoQuality: Boolean,
    /** What is playing and what the server converts. */
    val stream: StreamInfo,
    val audioTracks: List<AudioTrack>,
    val audioIndex: Int?,
    val subtitles: List<SubtitleTrack>,
    /** The track shown, or -1. */
    val subtitleIndex: Int,
    val chapters: List<Chapter>,
    /** "Skip Intro" and the like, while offered. */
    val skipTitle: String?,
    /** Quality changes so far, oldest first. */
    val events: List<QualityEvent>,
    /** A step down waiting for an answer (acceptProposal / dismissProposal). */
    val proposal: QualityEvent?,
    /** Playback stopped; the player stays open. */
    val error: PlaybackError?,
    val ai3d: AI3DState,
    /** What each quality level would send of this title; empty offline or for spatial video. */
    val levels: List<LevelPlan> = emptyList(),
    /** The sound format asked for, and what each would do with this title (PlaybackSession.selectAudioFormat). */
    val audioFormat: AudioFormat = AudioFormat.Automatic,
    val audioFormats: List<AudioFormatChoice> = emptyList(),
) {
    val severity: Severity
        get() = severity(stream, userCapped = !autoQuality && quality != StreamQuality.Original &&
            quality != StreamQuality.Auto, steppedDown = events.any { it.applied && it.reason == QualityReason.Stalled })

    companion object {
        /** [plan] is the session's plan as it now stands. */
        fun of(
            plan: JsonObject, positionSeconds: Double, durationSeconds: Double, paused: Boolean, buffering: Boolean,
            speed: Float, subtitleIndex: Int, skipTitle: String?, events: List<QualityEvent>,
            proposal: QualityEvent?, error: PlaybackError?,
        ): NowPlayingState {
            val parsed = PlaybackPlan.from(plan, plan.string("name") ?: "Convolution")
            return NowPlayingState(
                itemId = parsed.itemId, title = parsed.title, offline = parsed.offline, stereo = parsed.stereo,
                positionSeconds = positionSeconds, durationSeconds = durationSeconds, paused = paused,
                buffering = buffering, speed = speed, quality = StreamQuality.of(plan.string("quality")),
                autoQuality = plan.bool("autoQuality") ?: false, stream = parsed.streaming,
                audioTracks = parsed.audioTracks, audioIndex = parsed.audioIndex, subtitles = parsed.subtitles,
                subtitleIndex = subtitleIndex, chapters = parsed.chapters, skipTitle = skipTitle, events = events,
                proposal = proposal, error = error,
                // Video conversion to 3D has its slot here; nothing fills it yet.
                ai3d = AI3DState.Unavailable(
                    if (parsed.stereo != "Mono") AI3DUnavailable.AlreadyStereo else AI3DUnavailable.NotBuiltYet),
                levels = levelPlans(plan),
                audioFormat = AudioFormat.of(plan.string("audioFormat")),
                audioFormats = audioFormatChoices(plan),
            )
        }
    }
}

object NowPlaying {
    private val current = MutableStateFlow<NowPlayingState?>(null)
    /** Null when nothing is playing. */
    val state = current.asStateFlow()

    @JvmStatic
    fun publish(
        plan: String, positionSeconds: Double, durationSeconds: Double, paused: Boolean, buffering: Boolean,
        speed: Float, subtitleIndex: Int, skipTitle: String?, events: List<QualityEvent>, proposal: QualityEvent?,
        error: PlaybackError?,
    ) {
        val json = parseObject(plan) ?: return
        current.value = NowPlayingState.of(json, positionSeconds, durationSeconds, paused, buffering, speed,
            subtitleIndex, skipTitle, events.toList(), proposal, error)
    }

    @JvmStatic
    fun clear() {
        current.value = null
    }
}
