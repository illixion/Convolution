package com.illixion.convolution.ui.player

import com.illixion.convolution.data.AudioStreamInfo
import com.illixion.convolution.data.Chapter
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.LevelPlan
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.data.PlaybackInfoDisplay
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.QualityReason
import com.illixion.convolution.data.Severity
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleTrack

/** The picture as the decoder reports it, through PlaybackSession.Host.picture. */
data class DecodedPicture(val width: Int, val height: Int, val ready: Boolean, val packing: Int, val aspect: Float)

/** How long the controls stay after the last touch while a title plays. */
const val CONTROLS_HIDE_MILLIS = 4000L

/** Up Next is offered this many seconds before the end when no credits are marked. */
const val UP_NEXT_LAST_SECONDS = 20.0

/** The autoplay countdown on the Up Next card. */
const val UP_NEXT_COUNTDOWN_SECONDS = 10

/** Previous restarts the chapter once it is this far in, else it goes to the one before. */
private const val CHAPTER_RESTART_SECONDS = 3.0

/** Controls hide only while something is playing and nothing is waiting to be read or pressed. */
fun controlsStay(autoHide: Boolean, paused: Boolean, panelOpen: Boolean, failed: Boolean, opening: Boolean): Boolean =
    !autoHide || paused || panelOpen || failed || opening

/** The chapter playing at [position], or -1 before the first. */
fun currentChapter(position: Double, chapters: List<Chapter>): Int =
    chapters.indexOfLast { it.startSeconds <= position + 0.25 }

/** Where Previous lands: the start of this chapter, the one before it, or the start of the title. */
fun previousTarget(position: Double, chapters: List<Chapter>): Double {
    val here = currentChapter(position, chapters)
    if (here < 0) return 0.0
    if (position - chapters[here].startSeconds > CHAPTER_RESTART_SECONDS) return chapters[here].startSeconds
    return chapters.getOrNull(here - 1)?.startSeconds ?: 0.0
}

/** The next chapter's start, or null in the last one. */
fun nextChapterStart(position: Double, chapters: List<Chapter>): Double? =
    chapters.getOrNull(currentChapter(position, chapters) + 1)?.startSeconds

/** The episode after [current] in a loaded season, or null when it is the last listed. */
fun episodeAfter(current: LibraryItem, episodes: List<LibraryItem>): LibraryItem? {
    val here = episodes.indexOfFirst { it.id == current.id }
    return if (here < 0) null else episodes.getOrNull(here + 1)
}

/** The Up Next card shows at the credits, or near the end when none are marked. */
fun upNextDue(skipKind: String?, position: Double, duration: Double): Boolean =
    skipKind == "outro" || (duration > 60 && duration - position <= UP_NEXT_LAST_SECONDS)

/** The end has been reached, within the slack players park at. */
fun atEnd(position: Double, duration: Double): Boolean = duration > 0 && position >= duration - 0.75

/**
 * A step in quality the person didn't choose is shown in the button as well:
 * "Auto · 1080p 20". Null for a level that needs no suffix.
 */
fun stepSuffix(autoQuality: Boolean, quality: StreamQuality): String? {
    if (!autoQuality) return null
    return when (quality) {
        StreamQuality.Auto, StreamQuality.Original -> null
        StreamQuality.Mbps40 -> "4K 40"
        StreamQuality.Mbps30 -> "1440p 30"
        StreamQuality.Mbps20 -> "1080p 20"
        StreamQuality.Mbps10 -> "1080p 10"
        StreamQuality.Mbps4 -> "720p 4"
        StreamQuality.Mbps1_5 -> "480p 1.5"
    }
}

/** What the server is converting a stream into, for the chip and the panel. */
data class Sent(
    val videoConverted: Boolean,
    val videoCodec: String,
    /** The largest picture asked for when converting; the server keeps the shape inside it. */
    val width: Int,
    val height: Int,
    val audioConverted: Boolean,
    val audioCodec: String,
    val audioChannels: Int,
)

/** What the stream carries after any conversion; the source's own facts where nothing changes. */
fun sent(now: NowPlayingState): Sent {
    val video = now.stream.video
    val audio = now.stream.audio
    return Sent(
        videoConverted = video?.converted == true,
        videoCodec = if (video?.converted == true) video.targetCodec ?: video.codec else video?.codec.orEmpty(),
        width = if (video?.converted == true) video.targetWidth ?: video.width else video?.width ?: 0,
        height = if (video?.converted == true) video.targetHeight ?: video.height else video?.height ?: 0,
        audioConverted = audio?.converted == true,
        audioCodec = audioSentCodec(audio),
        audioChannels = audio?.let { if (it.converted) it.targetChannels ?: it.channels else it.channels } ?: 0,
    )
}

private fun audioSentCodec(audio: AudioStreamInfo?): String =
    if (audio == null) "" else if (audio.converted) audio.targetCodec ?: audio.codec else audio.codec

/** The second line of the chip: what is on screen and in the stream. */
data class ChipFacts(
    val width: Int,
    val height: Int,
    val frameRate: Double,
    /** The source's range; null for SDR and unknown. */
    val range: String?,
    /** The display or the conversion shows that HDR picture as SDR. */
    val shownAsSdr: Boolean,
    val videoCodec: String,
    val audioCodec: String,
    val audioChannels: Int,
    /** The level playing is one a stall forced. */
    val stalled: Boolean = false,
)

/** Whether [quality] is where a stall put it, rather than a level picked since. */
fun steppedByStall(events: List<QualityEvent>, quality: StreamQuality): Boolean =
    events.lastOrNull()?.let { it.applied && it.reason == QualityReason.Stalled && it.to == quality } == true

/** The decoder's size once it has shown a frame, else what was asked for. */
fun chipFacts(now: NowPlayingState, decoded: DecodedPicture?, info: MediaInfo?): ChipFacts {
    val sent = sent(now)
    val ready = decoded?.takeIf { it.ready && it.width > 0 }
    val range = now.stream.video?.range?.takeIf { it.isNotEmpty() && !it.equals("SDR", true) && !it.equals("Unknown", true) }
    val notes = now.stream.notes
    return ChipFacts(
        width = ready?.width ?: sent.width,
        height = ready?.height ?: sent.height,
        frameRate = info?.video?.frameRate ?: 0.0,
        range = range,
        shownAsSdr = range != null &&
            (PlaybackNote.HdrOnSdrDisplay in notes || PlaybackNote.HdrConvertedToSdr in notes),
        videoCodec = sent.videoCodec,
        audioCodec = sent.audioCodec,
        audioChannels = sent.audioChannels,
        stalled = steppedByStall(now.events, now.quality),
    )
}

/** Whether the chip is shown with the controls (the "Playback info" setting). */
fun showChip(display: PlaybackInfoDisplay, severity: Severity, method: StreamMethod, notes: List<PlaybackNote>): Boolean =
    when (display) {
        PlaybackInfoDisplay.Always -> true
        PlaybackInfoDisplay.Never -> false
        PlaybackInfoDisplay.WhenOff -> severity != Severity.Normal || method != StreamMethod.DirectPlay ||
            notes.any {
                it == PlaybackNote.HdrOnSdrDisplay || it == PlaybackNote.HdrConvertedToSdr ||
                    it == PlaybackNote.AudioDownmixed
            }
    }

/** What a quality level would cost the picture and sound of this title. */
data class LevelCost(
    val method: StreamMethod,
    val videoCodec: String = "",
    val height: Int = 0,
    val audioCodec: String = "",
    val audioChannels: Int = 0,
    val hdrLost: Boolean = false,
    val objectsLost: Boolean = false,
    val downmixed: Boolean = false,
)

fun levelCost(level: LevelPlan): LevelCost {
    val video = level.stream.video?.takeIf { it.converted }
    val audio = level.stream.audio?.takeIf { it.converted }
    val notes = level.stream.notes
    return LevelCost(
        method = level.stream.method,
        videoCodec = video?.targetCodec.orEmpty(),
        height = video?.let { it.targetHeight ?: it.height } ?: 0,
        audioCodec = audio?.targetCodec.orEmpty(),
        audioChannels = audio?.let { it.targetChannels ?: it.channels } ?: 0,
        hdrLost = PlaybackNote.HdrConvertedToSdr in notes,
        // Objects are only in the stream while the sound is copied.
        objectsLost = audio != null && PlaybackNote.ObjectAudioNotRendered in notes,
        downmixed = PlaybackNote.AudioDownmixed in notes,
    )
}

/** Why a subtitle row can't be chosen. */
enum class SubtitleBlock { PictureTrack, NeedsServer }

data class SubtitleRow(val track: SubtitleTrack, val selected: Boolean, val blocked: SubtitleBlock?)

/** Every track stays listed; one that can't be shown says why. */
fun subtitleRows(tracks: List<SubtitleTrack>, selected: Int, offline: Boolean): List<SubtitleRow> = tracks.map {
    SubtitleRow(it, it.index == selected, when {
        !it.playable && !it.burnIn -> SubtitleBlock.PictureTrack
        it.burnIn && offline -> SubtitleBlock.NeedsServer
        else -> null
    })
}

private val TRADEMARKS = listOf(
    Regex("""(?i)\bdolby\s*digital\s*(plus\b|\+)""") to "E-AC-3",
    Regex("""(?i)\bdolby\s*digital\b""") to "AC-3",
    Regex("""(?i)\b(dolby\s*)?atmos\b""") to "object audio",
    Regex("""(?i)\bdolby\s*vision\b""") to "DV",
    Regex("""(?i)\bdolby\b\s*""") to "",
)

/** A server's name for a track without the trademarks the app never shows; what they name stays. */
fun plainName(name: String): String = TRADEMARKS.fold(name) { text, (mark, plain) -> mark.replace(text, plain) }.trim()

/** The subtitle track of [tracks] to carry over to the next episode, or -1 for none. */
fun carriedSubtitle(current: List<SubtitleTrack>, selected: Int, tracks: List<SubtitleTrack>): Int {
    val language = current.firstOrNull { it.index == selected }?.language ?: return -1
    return tracks.firstOrNull { it.playable && it.language == language }?.index ?: -1
}
