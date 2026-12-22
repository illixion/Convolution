package com.illixion.convolution.ui.contracts

import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AudioTrack
import com.illixion.convolution.data.AudioStreamInfo
import com.illixion.convolution.data.Chapter
import com.illixion.convolution.data.ConversionReason
import com.illixion.convolution.data.LevelPlan
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.data.PlaybackError
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.Severity
import com.illixion.convolution.data.StreamInfo
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleTrack
import com.illixion.convolution.data.VideoStreamInfo
import com.illixion.convolution.data.severity

/**
 * Commands to the one playing title. The shell implements it over
 * PlaybackSession; every command is safe when nothing is playing.
 */
interface PlayerActions {
    fun setPlaying(playing: Boolean)
    fun togglePlayPause()
    fun seekTo(seconds: Double)
    fun seekBy(seconds: Int)
    fun setSpeed(speed: Float)
    fun selectAudio(index: Int)
    /** The person's choice of sound format; it is remembered. */
    fun selectAudioFormat(format: AudioFormat) {}
    /** -1 turns subtitles off; a picture track is burned in by the server. */
    fun selectSubtitle(index: Int)
    /** The person's choice; it is remembered. */
    fun selectQuality(quality: StreamQuality)
    /** Accepts the step down the player is proposing. */
    fun acceptQualityProposal()
    fun dismissQualityProposal()
    fun skipSegment()
    fun retry()
    fun convertOnServer()
    /** Ends playback and reports the position. */
    fun stop()
    /** Brings up the player for the playing title. */
    fun showPlayer()
    /** Moves the playing title into the passthrough player. */
    fun showSpatialPlayer() {}
}

/** How a title reaches the headset and what is converted on the way (spec §5). */
data class PlaybackInfoUi(
    val severity: Severity,
    val method: StreamMethod,
    val reasons: List<ConversionReason>,
    val notes: List<PlaybackNote>,
    val video: VideoStreamInfo?,
    val audio: AudioStreamInfo?,
    /** Codec names, e.g. "DTS-HD MA 6ch → FLAC 6ch"; null when nothing is converted. */
    val conversions: String?,
    val offline: Boolean = false,
    /** Before Play: what the planner expects, not what is playing. */
    val predicted: Boolean = false,
) {
    companion object {
        fun of(now: NowPlayingState) = of(now.stream, now.severity, now.offline, predicted = false)

        /** For a detail page: what [quality] would do with this title. */
        fun predicted(info: MediaInfo, quality: StreamQuality, stream: StreamInfo = info.stream) = of(
            stream,
            severity(stream, userCapped = quality != StreamQuality.Auto && quality != StreamQuality.Original,
                steppedDown = false),
            offline = false, predicted = true)

        private fun of(stream: StreamInfo, severity: Severity, offline: Boolean, predicted: Boolean) = PlaybackInfoUi(
            severity, stream.method, stream.reasons, stream.notes, stream.video, stream.audio, stream.conversions(),
            offline, predicted)
    }
}

/** An audio or subtitle choice, for the track pickers. */
data class TrackUi(
    val index: Int,
    /** The server's name for the track. */
    val name: String,
    val language: String = "",
    val selected: Boolean = false,
    val codec: String = "",
    /** "5.1", "7.1"… when the server says; otherwise [channels] tells. */
    val layout: String = "",
    val channels: Int = 0,
    /** Carries objects. User-facing text says "object audio", never a trademark. */
    val objectAudio: Boolean = false,
    /** The headset can't play it from the file, so choosing it converts the sound. */
    val converted: Boolean = false,
    /** A picture subtitle the server draws into the video. */
    val burnIn: Boolean = false,
    val forced: Boolean = false,
)

fun audioTracksUi(tracks: List<AudioTrack>, selected: Int?): List<TrackUi> = tracks.map {
    TrackUi(it.index, it.name, it.language, it.index == selected, codec = it.codec, layout = it.layout,
        channels = it.channels, objectAudio = it.spatialFormat != null, converted = !it.supported)
}

/** The tracks worth offering; a picker adds "Off" (-1) itself. */
fun subtitleTracksUi(tracks: List<SubtitleTrack>, selected: Int): List<TrackUi> =
    tracks.filter { it.playable || it.burnIn }.map {
        TrackUi(it.index, it.name, it.language, it.index == selected, codec = it.codec, burnIn = it.burnIn,
            forced = it.forced)
    }

/** A quality level and, when the title is known, what it would do with it. */
data class QualityUi(
    val quality: StreamQuality,
    val selected: Boolean,
    val method: StreamMethod? = null,
    /** The picture's height as it would be sent, when the server converts it. */
    val height: Int? = null,
    /** The height a server that can't encode HEVC would send, when smaller. */
    val fallbackHeight: Int? = null,
)

fun qualitiesUi(selected: StreamQuality, levels: List<LevelPlan> = emptyList()): List<QualityUi> =
    StreamQuality.entries.map { quality ->
        val plan = levels.firstOrNull { it.quality == quality }
        QualityUi(quality, quality == selected, plan?.stream?.method, plan?.stream?.video?.targetHeight,
            plan?.stream?.video?.fallbackHeight)
    }

val PLAYBACK_SPEEDS = listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f)

/** What a player draws. */
data class PlayerUiState(
    val itemId: String,
    val title: String,
    val positionSeconds: Double,
    val durationSeconds: Double,
    val paused: Boolean,
    val buffering: Boolean,
    val speed: Float,
    /** "Skip Intro" and the like, while offered. */
    val skipTitle: String?,
    val info: PlaybackInfoUi,
    val audio: List<TrackUi>,
    val subtitles: List<TrackUi>,
    val qualities: List<QualityUi>,
    val ai3d: Ai3dUi,
    val chapters: List<Chapter>,
    /** A step down waiting for an answer. */
    val proposal: QualityEvent?,
    /** Quality changes so far; the newest applied one is what a banner tells about. */
    val events: List<QualityEvent>,
    val error: PlaybackError?,
    /** Jellyfin's Video3DFormat, or "Mono". */
    val stereo: String,
    val offline: Boolean,
) {
    companion object {
        fun of(now: NowPlayingState) = PlayerUiState(
            itemId = now.itemId, title = now.title, positionSeconds = now.positionSeconds,
            durationSeconds = now.durationSeconds, paused = now.paused, buffering = now.buffering, speed = now.speed,
            skipTitle = now.skipTitle, info = PlaybackInfoUi.of(now),
            audio = audioTracksUi(now.audioTracks, now.audioIndex),
            subtitles = subtitleTracksUi(now.subtitles, now.subtitleIndex),
            qualities = qualitiesUi(if (now.autoQuality) StreamQuality.Auto else now.quality, now.levels),
            ai3d = ai3dUi(now.ai3d, wanted = false), chapters = now.chapters, proposal = now.proposal,
            events = now.events, error = now.error, stereo = now.stereo, offline = now.offline,
        )
    }
}
