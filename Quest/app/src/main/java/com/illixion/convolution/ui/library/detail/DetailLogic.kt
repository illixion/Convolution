package com.illixion.convolution.ui.library.detail

import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AudioTrack
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.SeriesState
import com.illixion.convolution.data.StreamInfo
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleTrack
import com.illixion.convolution.data.preferredSubtitle
import com.illixion.convolution.ui.components.codecText
import com.illixion.convolution.ui.components.rangeText
import com.illixion.convolution.ui.components.resolutionText
import com.illixion.convolution.ui.contracts.PlayChoice
import java.util.Locale

/**
 * The rules of the title pages: what is preselected, what is predicted and how a
 * file's facts read. Free of Android and Compose, so it can be tested.
 */

/** What was chosen on a title page; null leaves it to the settings. */
data class DetailChoices(
    val audioIndex: Int? = null,
    /** -1 is Off. */
    val subtitleIndex: Int? = null,
    val quality: StreamQuality? = null,
    val audioFormat: AudioFormat? = null,
)

/** The subtitle track the page shows as selected: the choice, else the preferred language; -1 is none. */
fun selectedSubtitle(tracks: List<SubtitleTrack>, preferredLanguage: String, chosen: Int?): Int =
    chosen ?: preferredSubtitle(tracks, preferredLanguage)?.index ?: -1

/** [selected] when it is a picture track the server would have to draw into the video. */
fun burnedSubtitle(tracks: List<SubtitleTrack>, selected: Int?): Int? =
    selected?.takeIf { wanted -> tracks.any { it.index == wanted && it.burnIn } }

/**
 * What Play is asked for. Only what was chosen goes along, so a downloaded copy
 * still plays when nothing about the stream was changed, and none of it becomes
 * a new default.
 */
fun detailPlayChoice(
    choices: DetailChoices,
    info: MediaInfo?,
    preferredLanguage: String,
    startOver: Boolean = false,
): PlayChoice {
    // With no facts about the file there is no preselection, and the player asks.
    val selected = if (info == null) choices.subtitleIndex
        else selectedSubtitle(info.subtitles, preferredLanguage, choices.subtitleIndex)
    val burn = burnedSubtitle(info?.subtitles.orEmpty(), selected)
    return PlayChoice(
        quality = choices.quality, audioIndex = choices.audioIndex, audioFormat = choices.audioFormat,
        subtitleIndex = if (burn != null) -1 else selected, burnSubtitleIndex = burn,
        startOver = startOver, remember = false,
    )
}

/** Whether Play would use the downloaded copy: nothing about the stream was changed. */
fun playsFromDownload(download: DownloadEntry?, choices: DetailChoices, burned: Int?): Boolean =
    download?.status == DownloadStatus.Ready && choices.quality == null && choices.audioIndex == null &&
        choices.audioFormat == null && burned == null

/** The track that would play. */
fun playingTrack(info: MediaInfo, chosen: Int?): AudioTrack? =
    info.audioTracks.firstOrNull { it.index == (chosen ?: info.audioIndex) } ?: info.audioTracks.firstOrNull()

/** How the title would reach the headset. The server's 3D conversion replaces any quality. */
fun predictedStream(info: MediaInfo, quality: StreamQuality): StreamInfo =
    if (info.spatialVideo) info.stream
    else info.levels.firstOrNull { it.quality == quality }?.stream ?: info.stream

private val TRADEMARKS = Regex("dolby|atmos", RegexOption.IGNORE_CASE)

/** A string from the server or a file, unless it carries a name the app never shows. */
fun plainText(text: String): String? = text.trim().takeIf { it.isNotEmpty() && !TRADEMARKS.containsMatchIn(it) }

fun videoCodecLabel(codec: String, profile: String): String =
    listOf(codecText(codec), plainText(profile).orEmpty()).filter(String::isNotEmpty).joinToString(" ")

/** DTS says in its profile which of its forms it is; the others are named by codec. */
fun audioCodecLabel(codec: String, profile: String): String =
    if (!codec.equals("dts", ignoreCase = true)) codecText(codec) else when {
        profile.contains("HD MA", ignoreCase = true) -> "DTS-HD MA"
        profile.contains("HD HRA", ignoreCase = true) || profile.contains("HD High", ignoreCase = true) -> "DTS-HD HRA"
        else -> "DTS"
    }

/** "DV 8.1", "HDR10", "HLG"; empty for SDR. */
fun rangeLabel(range: String, dolbyVisionProfile: Int?): String = when {
    range.startsWith("DOVI", ignoreCase = true) -> {
        // Profile 8's second number says which plain picture it also carries.
        val compatible = if (dolbyVisionProfile == 8) when {
            range.endsWith("HDR10", ignoreCase = true) || range.endsWith("HDR10Plus", ignoreCase = true) -> ".1"
            range.endsWith("SDR", ignoreCase = true) -> ".2"
            range.endsWith("HLG", ignoreCase = true) -> ".4"
            else -> ""
        } else ""
        if (dolbyVisionProfile == null) "DV" else "DV $dolbyVisionProfile$compatible"
    }
    range.isBlank() || range.equals("SDR", ignoreCase = true) || range.equals("Unknown", ignoreCase = true) -> ""
    else -> rangeText(range)
}

/** The layout to put into words: surround only, without ffmpeg's "(side)"; mono and stereo go by count. */
fun layoutName(layout: String, channels: Int): String = if (channels in 1..2) "" else layout.substringBefore('(')

/** "5.1" and "7.1", from the file's layout or its channel count; empty below surround. */
fun surroundLabel(layout: String, channels: Int): String = when {
    channels < 3 -> ""
    layout.isNotEmpty() -> layoutName(layout, channels)
    channels == 6 -> "5.1"
    channels == 8 -> "7.1"
    else -> ""
}

/** A badge under a title. The two that are words are put into words by the screen. */
sealed interface DetailBadge {
    data class Fact(val text: String) : DetailBadge
    data object ThreeD : DetailBadge
    /** A fact about the file; the headset doesn't render the objects yet. */
    data object ObjectAudio : DetailBadge
}

/** True for a file that carries two eyes, whether or not the headset can show them. */
fun isStereo(item: LibraryItem?, info: MediaInfo?): Boolean =
    (item != null && item.stereo != "Mono") || (info?.video?.stereo ?: "Mono") != "Mono" || info?.spatialVideo == true

/** The packings PlaybackSession draws to each eye. Anything else, such as MVC, plays as one picture. */
private val PACKED_STEREO = setOf("HalfSideBySide", "FullSideBySide", "HalfTopAndBottom", "FullTopAndBottom")

/** Whether Play would show it in 3D: a packed file, or spatial video the server converts. */
fun playsInStereo(item: LibraryItem?, info: MediaInfo?): Boolean =
    info?.spatialVideo == true || (item?.stereo in PACKED_STEREO) || (info?.video?.stereo in PACKED_STEREO)

/** 4K · DV 8.1 · 3D · 7.1 · Object audio · HEVC, leaving out what isn't known. */
fun detailBadges(item: LibraryItem, info: MediaInfo?, chosenAudio: Int? = null): List<DetailBadge> = buildList {
    val video = info?.video
    video?.let { resolutionText(it.width, it.height) }?.takeIf { it.isNotEmpty() }?.let { add(DetailBadge.Fact(it)) }
    video?.let { rangeLabel(it.range, it.dolbyVisionProfile) }?.takeIf { it.isNotEmpty() }
        ?.let { add(DetailBadge.Fact(it)) }
    if (isStereo(item, info)) add(DetailBadge.ThreeD)
    info?.let { playingTrack(it, chosenAudio) }?.let { surroundLabel(it.layout, it.channels) }
        ?.takeIf { it.isNotEmpty() }?.let { add(DetailBadge.Fact(it)) }
    if (info?.audioTracks?.any { it.spatialFormat != null } == true) add(DetailBadge.ObjectAudio)
    video?.codec?.takeIf { it.isNotEmpty() }?.let { add(DetailBadge.Fact(codecText(it))) }
}

/** What becomes of the file's picture range on the way to this display. */
enum class RangeShown { AsIs, OnSdrDisplay, ConvertedToSdr, BaseLayerOnly }

/** The pieces of the "Plays as" line; the words go around them. */
data class PlaysAs(
    val method: StreamMethod,
    val downloaded: Boolean,
    /** "HEVC Main 10", or "H.264 1080p" when the server converts it. */
    val picture: String,
    /** "HDR10", "DV 8.1"; empty for SDR. */
    val range: String,
    val rangeShown: RangeShown,
    val channels: Int,
    val layout: String,
)

fun playsAs(info: MediaInfo, quality: StreamQuality, downloaded: Boolean, chosenAudio: Int?): PlaysAs {
    // A copy already here is played as it is, so only what the display does to it still applies.
    val stream = predictedStream(info, if (downloaded) StreamQuality.Original else quality)
    val video = stream.video?.takeUnless { downloaded }
    val source = info.video
    val track = playingTrack(info, chosenAudio)
    val picture = when {
        video?.converted == true -> listOf(codecText(video.targetCodec.orEmpty()),
            video.targetHeight?.let { "${it}p" }.orEmpty()).filter(String::isNotEmpty).joinToString(" ")
        source != null -> videoCodecLabel(source.codec, source.profile)
        video != null -> codecText(video.codec)
        else -> ""
    }
    val shown = when {
        PlaybackNote.HdrConvertedToSdr in stream.notes && !downloaded -> RangeShown.ConvertedToSdr
        PlaybackNote.HdrOnSdrDisplay in stream.notes -> RangeShown.OnSdrDisplay
        PlaybackNote.DolbyVisionBaseLayer in stream.notes -> RangeShown.BaseLayerOnly
        else -> RangeShown.AsIs
    }
    val audio = stream.audio?.takeUnless { downloaded }
    val converted = audio?.converted == true
    return PlaysAs(
        if (downloaded) StreamMethod.DirectPlay else stream.method, downloaded, picture,
        source?.let { rangeLabel(it.range, it.dolbyVisionProfile) }.orEmpty(), shown,
        channels = if (converted) audio?.targetChannels ?: audio?.channels ?: 0 else track?.channels ?: audio?.channels ?: 0,
        layout = if (converted) "" else track?.layout.orEmpty(),
    )
}

/** What a quality level costs on this file, for the second line of its row. */
data class QualityCost(
    val method: StreamMethod,
    /** What the server converts to: "H.264", "AAC". Null when that part is left as it is. */
    val videoCodec: String?,
    val height: Int?,
    val audioCodec: String?,
    val losesHdr: Boolean,
    val losesObjects: Boolean,
)

fun qualityCost(level: StreamInfo, track: AudioTrack?): QualityCost {
    val video = level.video?.takeIf { it.converted }
    val audio = level.audio?.takeIf { it.converted }
    return QualityCost(
        level.method, video?.targetCodec?.let(::codecText), video?.targetHeight,
        audio?.targetCodec?.let(::codecText),
        losesHdr = PlaybackNote.HdrConvertedToSdr in level.notes,
        losesObjects = audio != null && track?.spatialFormat != null,
    )
}

/** Jellyfin's subtitle codec names, as people know them. */
fun subtitleCodecLabel(codec: String): String = when (codec.lowercase()) {
    "subrip", "srt" -> "SRT"
    "webvtt", "vtt" -> "WebVTT"
    "ass", "ssa" -> "ASS"
    "pgssub", "pgs", "hdmv_pgs_subtitle" -> "PGS"
    "dvdsub", "dvd_subtitle", "vobsub" -> "VobSub"
    "dvbsub", "dvb_subtitle" -> "DVB"
    "mov_text", "tx3g" -> "TX3G"
    else -> codec.uppercase()
}

/** ISO 639-2's second set of codes, which files use as often as the first. */
private val BIBLIOGRAPHIC = mapOf(
    "alb" to "sq", "arm" to "hy", "baq" to "eu", "bur" to "my", "chi" to "zh", "cze" to "cs", "dut" to "nl",
    "fre" to "fr", "geo" to "ka", "ger" to "de", "gre" to "el", "ice" to "is", "mac" to "mk", "mao" to "mi",
    "may" to "ms", "per" to "fa", "rum" to "ro", "slo" to "sk", "tib" to "bo", "wel" to "cy",
)

private val THREE_LETTER: Map<String, String> by lazy {
    Locale.getISOLanguages().mapNotNull { code ->
        runCatching { Locale.forLanguageTag(code).isO3Language to code }.getOrNull()
    }.toMap() + BIBLIOGRAPHIC
}

/** "eng" as "English" in the reader's language; null when the file doesn't say. */
fun languageName(code: String, display: Locale = Locale.getDefault()): String? {
    val tag = code.trim().lowercase(Locale.ROOT)
    if (tag.isEmpty() || tag in setOf("und", "mis", "zxx")) return null
    val two = if (tag.length == 2) tag else THREE_LETTER[tag] ?: return null
    val name = Locale.forLanguageTag(two).getDisplayLanguage(display)
    return name.takeIf { it.isNotEmpty() && !it.equals(two, ignoreCase = true) }
        ?.replaceFirstChar { it.titlecase(display) }
}

/**
 * A track's name, from its language and the file's own title: never the
 * server's composed one, which carries trademarks.
 */
fun trackName(language: String, title: String, fallback: String, display: Locale = Locale.getDefault()): String {
    val spoken = languageName(language, display)
    val own = plainText(title)?.takeIf { !it.equals(spoken, ignoreCase = true) }
    return listOfNotNull(spoken, own).joinToString(" · ").ifEmpty { fallback }
}

/** "24.8 Mbps" or "640 kbps"; empty when unknown. */
fun bitrateText(bitsPerSecond: Int): String = when {
    bitsPerSecond >= 1_000_000 -> String.format(Locale.ROOT, "%.1f Mbps", bitsPerSecond / 1_000_000.0)
    bitsPerSecond > 0 -> "${bitsPerSecond / 1000} kbps"
    else -> ""
}

fun sizeText(bytes: Long): String = when {
    bytes >= 1_000_000_000 -> String.format(Locale.ROOT, "%.1f GB", bytes / 1_000_000_000.0)
    bytes > 0 -> "${maxOf(1, bytes / 1_000_000)} MB"
    else -> ""
}

/** The server lists an MP4 as every name its family goes by. */
fun containerText(container: String): String {
    val names = container.lowercase().split(',').map(String::trim).filter(String::isNotEmpty)
    return when {
        "mp4" in names || "m4v" in names -> "MP4"
        "mkv" in names || "matroska" in names -> "MKV"
        "mpegts" in names || "ts" in names -> "MPEG-TS"
        else -> names.firstOrNull()?.uppercase().orEmpty()
    }
}

/** What the series' Play button plays: Up Next, else the first unwatched of the listed season. */
fun seriesPlayTarget(state: SeriesState): LibraryItem? =
    state.nextUp ?: state.episodes.items.firstOrNull { !it.played } ?: state.episodes.items.firstOrNull()

/** The episode to open scrolled to, when Up Next isn't already near the top of its season. */
fun upNextIndex(episodes: List<LibraryItem>, nextUp: LibraryItem?): Int? =
    episodes.indexOfFirst { it.id == nextUp?.id }.takeIf { it > 1 }
