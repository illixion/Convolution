package com.illixion.convolution.data

import kotlinx.serialization.json.*

/** What is played, what is converted on the way, and the choices behind it. */

data class SubtitleTrack(
    val index: Int,
    val name: String,
    val language: String,
    val forced: Boolean,
    /** Text the player draws itself. */
    val playable: Boolean,
    /** A picture track: choosing it has the server burn it into the video. */
    val burnIn: Boolean = false,
    /** A downloaded WebVTT file, for playing offline. */
    val filePath: String? = null,
    val codec: String = "",
    /** The file's own title for the track, apart from the server's composed [name]. */
    val title: String = "",
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("index", index); put("name", name); put("language", language)
        put("forced", forced); put("playable", playable); put("burnIn", burnIn); put("codec", codec)
        put("title", title)
        filePath?.let { put("filePath", it) }
    }

    companion object {
        fun from(json: JsonObject) = SubtitleTrack(
            index = json.int("index") ?: -1,
            name = json.string("name").orEmpty(),
            language = json.string("language").orEmpty(),
            forced = json.bool("forced") ?: false,
            playable = json.bool("playable") ?: false,
            burnIn = json.bool("burnIn") ?: false,
            filePath = json.string("filePath"),
            codec = json.string("codec").orEmpty(),
            title = json.string("title").orEmpty(),
        )
    }
}

/** The track to preselect: the preferred language, or a forced track when none was ever chosen. */
fun preferredSubtitle(tracks: List<SubtitleTrack>, language: String): SubtitleTrack? {
    val playable = tracks.filter { it.playable }
    return if (language.isEmpty()) playable.firstOrNull { it.forced }
    else playable.firstOrNull { languageKey(it.language) == languageKey(language) }
}

data class AudioTrack(
    /** Jellyfin's stream index. */
    val index: Int,
    val name: String,
    val language: String,
    val codec: String,
    val profile: String = "",
    val channels: Int = 2,
    val isDefault: Boolean = false,
    /** The headset decodes it from the file as it is. */
    val supported: Boolean = true,
    /** Its place among the file's own audio tracks. */
    val ordinal: Int? = null,
    /** "DolbyAtmos" or "DTSX" when it carries objects. */
    val spatialFormat: String? = null,
    /** "5.1", "7.1"…, when the server says. */
    val layout: String = "",
    val sampleRate: Int = 0,
    val bitrate: Int = 0,
    /** The file's own title for the track ("Commentary"), apart from the server's composed [name]. */
    val title: String = "",
) {
    companion object {
        fun from(json: JsonObject) = AudioTrack(
            index = json.int("index") ?: -1,
            name = json.string("name").orEmpty(),
            language = json.string("language").orEmpty(),
            codec = json.string("codec").orEmpty(),
            profile = json.string("profile").orEmpty(),
            channels = json.int("channels") ?: 2,
            isDefault = json.bool("default") ?: false,
            supported = json.bool("supported") ?: true,
            ordinal = json.int("ordinal"),
            spatialFormat = json.string("spatialFormat"),
            layout = json.string("layout").orEmpty(),
            sampleRate = json.int("sampleRate") ?: 0,
            bitrate = json.int("bitrate") ?: 0,
            title = json.string("title").orEmpty(),
        )
    }
}

enum class StreamMethod(val wire: String) {
    /** The file itself. */
    DirectPlay("directPlay"),
    /** Repackaged by the server; picture and sound are unchanged. */
    Remux("remux"),
    /** The sound is converted; the picture is unchanged. */
    AudioTranscode("audioTranscode"),
    VideoTranscode("videoTranscode");

    companion object {
        fun of(wire: String?) = entries.firstOrNull { it.wire == wire } ?: DirectPlay
    }
}

/** Why the file isn't played as it is. */
enum class ConversionReason(val wire: String) {
    Container("container"), VideoCodec("video_codec"), VideoBitDepth("video_bit_depth"),
    VideoChroma("video_chroma"), VideoSize("video_size"), VideoRange("video_range"),
    VideoNotRemuxable("video_not_remuxable"), AudioCodec("audio_codec"), AudioChannels("audio_channels"),
    AudioExternal("audio_external"), AudioNotRemuxable("audio_not_remuxable"), BitrateCap("bitrate_cap"),
    AudioPreference("audio_preference"),
    SubtitleBurnIn("subtitle_burn_in"), PlaybackFailed("playback_failed"), SpatialVideo("spatial_video"),
    Other("");

    companion object {
        fun of(wire: String) = entries.firstOrNull { it.wire == wire } ?: Other
    }
}

/** What differs from the file as it was made, whether or not it is converted. */
enum class PlaybackNote(val wire: String) {
    ObjectAudioNotRendered("object_audio_not_rendered"), DolbyVisionBaseLayer("dolby_vision_base_layer"),
    HdrOnSdrDisplay("hdr_on_sdr_display"), HdrConvertedToSdr("hdr_converted_to_sdr"),
    AudioLossy("audio_lossy"), AudioDownmixed("audio_downmixed"), VideoDownscaled("video_downscaled"),
    /** A server that can't encode HEVC would send the picture smaller. */
    VideoMayDownscale("video_may_downscale"),
    /** The sound was made smaller because the link can't carry it. */
    AudioNetwork("audio_network"),
    /** The sound asked for isn't what plays; [StreamInfo.audioFormatReason] says why. */
    AudioFormatUnavailable("audio_format_unavailable"),
    Other("");

    companion object {
        fun of(wire: String) = entries.firstOrNull { it.wire == wire } ?: Other
    }
}

data class VideoStreamInfo(
    val codec: String,
    val width: Int,
    val height: Int,
    val bitDepth: Int,
    /** Jellyfin's VideoRangeType of the source: SDR, HDR10, DOVIWithHDR10… */
    val range: String,
    val converted: Boolean,
    val targetCodec: String? = null,
    /** The size expected to arrive; the video's bitrate is all the level limits. */
    val targetWidth: Int? = null,
    val targetHeight: Int? = null,
    val targetBitrate: Int? = null,
    /** What a server that can't encode HEVC sends instead, when smaller. */
    val fallbackWidth: Int? = null,
    val fallbackHeight: Int? = null,
)

data class AudioStreamInfo(
    val index: Int,
    val codec: String,
    val profile: String,
    val channels: Int,
    val converted: Boolean,
    val targetCodec: String? = null,
    val targetChannels: Int? = null,
    /** What the sound costs as sent, bits a second (an estimate for a conversion). */
    val bitrate: Int? = null,
)

/**
 * Which kind of sound to ask for, independent of the picture's quality. A
 * choice a title or this headset can't meet falls back to [Automatic], and
 * [AudioFormatReason] says why.
 */
enum class AudioFormat(val wire: String) {
    /** The title's own track, untouched where the headset decodes it, else converted without loss. */
    Automatic("automatic"),
    /** Audio objects rendered as objects. Not built on Quest yet. */
    ObjectAudio("object"),
    /** Nothing lost from the source. */
    Lossless("lossless"),
    /** A lossy track, the file's own where it has one, at a fraction of the bandwidth. */
    Compressed("compressed"),
    /** A plain 5.1 channel mix without objects. */
    Surround("surround");

    companion object {
        fun of(wire: String?) = entries.firstOrNull { it.wire == wire } ?: Automatic
    }
}

/** Why a sound format isn't what plays. */
enum class AudioFormatReason(val wire: String) {
    /** The title has objects but this build can't render them; an object track decoded to channels is not object audio. */
    NoObjectRenderer("no_object_renderer"),
    NoObjects("no_objects"),
    SourceIsLossy("source_lossy"),
    SourceIsStereo("source_stereo"),
    NoDecoder("no_decoder"),
    /** The track picked can't meet it, though another could. */
    TrackPicked("track_picked"),
    Network("network"),
    Other("");

    companion object {
        fun of(wire: String?) = wire?.let { name -> entries.firstOrNull { it.wire == name } ?: Other }
    }
}

/** One way to ask for the sound, for this title: what it would send, or why it can't. */
data class AudioFormatChoice(val format: AudioFormat, val reason: AudioFormatReason?, val stream: AudioStreamInfo?) {
    val available: Boolean get() = reason == null

    companion object {
        fun from(json: JsonObject) = AudioFormatChoice(AudioFormat.of(json.string("format")),
            AudioFormatReason.of(json.string("reason")), json.obj("audio")?.let { StreamInfo.audioFrom(it) })
    }
}

data class StreamInfo(
    val method: StreamMethod = StreamMethod.DirectPlay,
    val reasons: List<ConversionReason> = emptyList(),
    val notes: List<PlaybackNote> = emptyList(),
    val video: VideoStreamInfo? = null,
    val audio: AudioStreamInfo? = null,
    /**
     * The track that would have played, when converting it would have cost
     * quality and an object-audio track the headset decodes plays instead.
     */
    val substitutedAudio: Int? = null,
    /** Why the chosen [AudioFormat] isn't what plays. */
    val audioFormatReason: AudioFormatReason? = null,
) {
    /** What the server converts, in codec names: "DTS-HD MA 6ch → FLAC 6ch". Null when nothing is. */
    fun conversions(): String? {
        val parts = buildList {
            video?.takeIf { it.converted }?.let {
                add("${codecName(it.codec)} ${it.height}p → ${codecName(it.targetCodec.orEmpty())} ${it.targetHeight ?: it.height}p")
            }
            audio?.takeIf { it.converted }?.let {
                val source = if (it.codec.equals("dts", true) && it.profile.isNotEmpty()) it.profile else codecName(it.codec)
                add("$source ${it.channels}ch → ${codecName(it.targetCodec.orEmpty())} ${it.targetChannels ?: it.channels}ch")
            }
        }
        return parts.takeIf { it.isNotEmpty() }?.joinToString(", ")
    }

    companion object {
        private fun codecName(codec: String) = when (codec.lowercase()) {
            "h264" -> "H.264"
            "hevc" -> "HEVC"
            "eac3" -> "E-AC-3"
            "ac3" -> "AC-3"
            "truehd" -> "TrueHD"
            "mpeg2video" -> "MPEG-2"
            else -> codec.uppercase()
        }

        fun from(json: JsonObject?): StreamInfo {
            if (json == null) return StreamInfo()
            fun strings(key: String) = (json[key] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
            return StreamInfo(
                method = StreamMethod.of(json.string("method")),
                reasons = strings("reasons").map(ConversionReason::of),
                notes = strings("notes").map(PlaybackNote::of),
                video = json.obj("video")?.let {
                    VideoStreamInfo(it.string("codec").orEmpty(), it.int("width") ?: 0, it.int("height") ?: 0,
                        it.int("bitDepth") ?: 8, it.string("range") ?: "SDR", it.bool("converted") ?: false,
                        it.string("targetCodec"), it.int("targetWidth"), it.int("targetHeight"),
                        it.int("targetBitrate"), it.int("fallbackWidth"), it.int("fallbackHeight"))
                },
                audio = json.obj("audio")?.let(::audioFrom),
                substitutedAudio = json.int("substitutedAudio"),
                audioFormatReason = AudioFormatReason.of(json.string("audioFormatReason")),
            )
        }

        internal fun audioFrom(json: JsonObject) = AudioStreamInfo(json.int("index") ?: -1,
            json.string("codec").orEmpty(), json.string("profile").orEmpty(), json.int("channels") ?: 2,
            json.bool("converted") ?: false, json.string("targetCodec"), json.int("targetChannels"),
            json.int("bitrate"))
    }
}

/** A title ready to open in PlaybackSession. */
data class PlaybackPlan(
    val itemId: String,
    val title: String,
    val subtitles: List<SubtitleTrack>,
    val audioTracks: List<AudioTrack>,
    val audioIndex: Int?,
    val streaming: StreamInfo,
    val offline: Boolean,
    val stereo: String,
    val chapters: List<Chapter>,
    val spatialVideo: Boolean,
    val json: JsonObject,
) {
    /** Tracks worth offering: text ones, and picture ones the server can burn in. */
    val selectableSubtitles: List<SubtitleTrack> get() = subtitles.filter { it.playable || it.burnIn }

    /** What PlaybackSession opens, with the chosen text subtitle track (-1 for none). */
    fun sessionJson(subtitleIndex: Int): String =
        JsonObject(json + mapOf("subtitleIndex" to JsonPrimitive(subtitleIndex),
                                "subtitlesOff" to JsonPrimitive(subtitleIndex < 0))).toString()

    companion object {
        fun from(json: JsonObject, title: String) = PlaybackPlan(
            itemId = json.string("itemID").orEmpty(),
            title = title,
            subtitles = json.objects("subtitles").map(SubtitleTrack::from),
            audioTracks = json.objects("audioTracks").map(AudioTrack::from),
            audioIndex = json.int("audioIndex"),
            streaming = StreamInfo.from(json.obj("streaming")),
            offline = json.bool("offline") ?: false,
            stereo = json.string("stereo") ?: "Mono",
            chapters = json.objects("chapters").map(Chapter::from),
            spatialVideo = json.bool("spatialVideo") ?: false,
            json = json,
        )
    }
}

/** Where AI 3D's depth comes from. */
enum class DepthSource { OnDevice, AnalysisComputer }

enum class AI3DUnavailable {
    /** Not wired up for this kind of title yet. */
    NotBuiltYet,
    AlreadyStereo, ModelNotInstalled,
    /** The depth model couldn't be downloaded; asking again tries again. */
    DownloadFailed,
    NotEnoughSpace,
    NoAnalysisComputer,
    /** The analysis computer's timestamps are the file's; a converted stream doesn't keep them. */
    ConvertedStream,
    Failed,
}

/** What AI 3D is doing while it prepares. */
enum class AI3DStep { DownloadingModel, LoadingModel, EstimatingDepth }

/** 2D shown as 3D, for a video or a photo. Video does not produce it yet. */
sealed interface AI3DState {
    data object Off : AI3DState
    /** [step] and [fraction] (of a download) are null where the source doesn't say. */
    data class Preparing(val source: DepthSource, val step: AI3DStep? = null, val fraction: Float? = null) : AI3DState
    data class Ready(val source: DepthSource) : AI3DState
    data class Unavailable(val reason: AI3DUnavailable) : AI3DState
}

/** What a photo viewer is doing with one picture. */
data class PhotoState(val photoId: String, val ai3d: AI3DState = AI3DState.Off)

data class Chapter(val title: String, val startSeconds: Double) {
    companion object {
        fun from(json: JsonObject) = Chapter(json.string("title").orEmpty(), json.double("start") ?: 0.0)
    }
}

/** The picture of a file as it is on the server. */
data class SourceVideo(
    val codec: String,
    val profile: String,
    val width: Int,
    val height: Int,
    val bitDepth: Int,
    val frameRate: Double,
    /** Jellyfin's VideoRangeType: SDR, HDR10, HLG, DOVI, DOVIWithHDR10… */
    val range: String,
    val dolbyVisionProfile: Int?,
    /** Jellyfin's Video3DFormat, or "Mono". */
    val stereo: String,
    val bitrate: Int,
) {
    companion object {
        fun from(json: JsonObject) = SourceVideo(
            json.string("codec").orEmpty(), json.string("profile").orEmpty(), json.int("width") ?: 0,
            json.int("height") ?: 0, json.int("bitDepth") ?: 8, json.double("frameRate") ?: 0.0,
            json.string("range") ?: "SDR", json.int("dolbyVisionProfile"), json.string("stereo") ?: "Mono",
            json.int("bitrate") ?: 0,
        )
    }
}

/** What one quality level would do with a title. */
data class LevelPlan(val quality: StreamQuality, val stream: StreamInfo)

/** The "levels" of a plan or a title's facts. */
internal fun levelPlans(json: JsonObject): List<LevelPlan> =
    json.objects("levels").map { LevelPlan(StreamQuality.of(it.string("quality")), StreamInfo.from(it)) }

/** What the plan says is being sent now. */
fun currentStream(plan: String): StreamInfo? = parseObject(plan)?.obj("streaming")?.let(StreamInfo::from)

/** What the plan says [quality] would send. */
fun predictedStream(plan: String, quality: String): StreamInfo? =
    parseObject(plan)?.let { json -> levelPlans(json).firstOrNull { it.quality.wire == quality }?.stream }

/** A title before it is played: what the file is, and how it would reach this headset. */
data class MediaInfo(
    val itemId: String,
    val container: String,
    val bitrate: Int,
    val sizeBytes: Long,
    val durationSeconds: Double,
    val video: SourceVideo?,
    val audioTracks: List<AudioTrack>,
    /** The track that would play. */
    val audioIndex: Int?,
    val subtitles: List<SubtitleTrack>,
    val chapters: List<Chapter>,
    /** The chosen quality's prediction: "Plays as…". */
    val stream: StreamInfo,
    val levels: List<LevelPlan>,
    /** Spatial video the server converts to side by side. */
    val spatialVideo: Boolean,
    /** The sound format in force, and what each would do with this title. */
    val audioFormat: AudioFormat = AudioFormat.Automatic,
    val audioFormats: List<AudioFormatChoice> = emptyList(),
) {
    companion object {
        fun from(json: JsonObject) = MediaInfo(
            itemId = json.string("itemID").orEmpty(),
            container = json.string("container").orEmpty(),
            bitrate = json.int("bitrate") ?: 0,
            sizeBytes = json.long("sizeBytes") ?: 0,
            durationSeconds = json.double("runtimeSeconds") ?: 0.0,
            video = json.obj("video")?.let(SourceVideo::from),
            audioTracks = json.objects("audioTracks").map(AudioTrack::from),
            audioIndex = json.int("audioIndex"),
            subtitles = json.objects("subtitles").map(SubtitleTrack::from),
            chapters = json.objects("chapters").map(Chapter::from),
            stream = StreamInfo.from(json.obj("streaming")),
            levels = levelPlans(json),
            spatialVideo = json.bool("spatialVideo") ?: false,
            audioFormat = AudioFormat.of(json.string("audioFormat")),
            audioFormats = audioFormatChoices(json),
        )
    }
}

internal fun audioFormatChoices(json: JsonObject): List<AudioFormatChoice> =
    json.objects("audioFormats").map(AudioFormatChoice::from)

/** What the server says it is doing for this headset's stream. */
data class TranscodingInfo(
    val videoDirect: Boolean,
    val audioDirect: Boolean,
    val videoCodec: String,
    val audioCodec: String,
    val audioChannels: Int,
    val bitrate: Int,
    val width: Int,
    val height: Int,
    /** "none" when the server encodes in software. */
    val hardware: String,
    /** Jellyfin's TranscodeReasons codes. */
    val reasons: List<String>,
) {
    companion object {
        fun from(json: JsonObject) = TranscodingInfo(
            json.bool("videoDirect") ?: false, json.bool("audioDirect") ?: false,
            json.string("videoCodec").orEmpty(), json.string("audioCodec").orEmpty(),
            json.int("audioChannels") ?: 0, json.int("bitrate") ?: 0, json.int("width") ?: 0,
            json.int("height") ?: 0, json.string("hardware").orEmpty(),
            (json["reasons"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty(),
        )
    }
}

/** How much the person should notice the way a title is playing. */
enum class Severity {
    Normal,
    /** They asked for it: a capped quality. */
    Chosen,
    /** Something failed or was lowered for them. */
    Issue,
}

fun severity(stream: StreamInfo, userCapped: Boolean, steppedDown: Boolean): Severity = when {
    steppedDown || ConversionReason.PlaybackFailed in stream.reasons -> Severity.Issue
    userCapped && ConversionReason.BitrateCap in stream.reasons -> Severity.Chosen
    else -> Severity.Normal
}

enum class QualityReason { Stalled, Chosen }

/** A quality change during playback, or one the player is proposing. */
data class QualityEvent(
    val from: StreamQuality,
    val to: StreamQuality,
    val reason: QualityReason,
    /** False while the player waits for the person to agree (StallPolicy.Ask). */
    val applied: Boolean,
    /** SystemClock.elapsedRealtime at the change. */
    val atMillis: Long,
    /**
     * What [to] sends: what it costs, in its notes. For a change applied, the
     * stream the server gave; for a proposal, the plan's prediction.
     */
    val stream: StreamInfo? = null,
)

enum class PlaybackErrorKind { Network, Container, AudioDecoder, VideoDecoder, Other }

/** Why playback stopped. The player stays open so this can be shown. */
data class PlaybackError(
    val kind: PlaybackErrorKind,
    /** Media3's PlaybackException.errorCode. */
    val code: Int,
    /** The server can be asked to convert the picture (PlaybackSession.convertOnServer). */
    val canConvert: Boolean,
)

/** Media3's error code ranges: 2xxx input, 3xxx parsing, 4xxx decoding, 5xxx audio output. */
fun playbackErrorKind(code: Int, audio: Boolean): PlaybackErrorKind = when (code) {
    in 2000..2999 -> PlaybackErrorKind.Network
    in 3000..3999 -> PlaybackErrorKind.Container
    in 4000..4999 -> if (audio) PlaybackErrorKind.AudioDecoder else PlaybackErrorKind.VideoDecoder
    in 5000..5999 -> PlaybackErrorKind.AudioDecoder
    else -> PlaybackErrorKind.Other
}

/** What the player may try by itself after an error, without costing picture or sound unasked. */
enum class Recovery { None, Remux, ConvertAudio }

fun automaticRecovery(kind: PlaybackErrorKind, tried: Set<Recovery>, offline: Boolean): Recovery = when {
    offline -> Recovery.None
    kind == PlaybackErrorKind.Container && Recovery.Remux !in tried -> Recovery.Remux
    kind == PlaybackErrorKind.AudioDecoder && Recovery.ConvertAudio !in tried -> Recovery.ConvertAudio
    else -> Recovery.None
}
