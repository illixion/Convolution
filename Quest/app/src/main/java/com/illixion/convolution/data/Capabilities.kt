package com.illixion.convolution.data

import kotlinx.serialization.json.*

/** One of the platform's decoders, reduced to what the playback planner needs. */
data class DecoderInfo(
    val mime: String,
    val hardware: Boolean,
    /** MediaCodecInfo.CodecProfileLevel profile constants. */
    val profiles: List<Int> = emptyList(),
    val maxWidth: Int = 0,
    val maxHeight: Int = 0,
    val maxChannels: Int = 0,
)

/**
 * Containers Media3 1.5's extractors read. M2TS is not one: its packets are 192
 * bytes and the transport stream extractor expects 188.
 */
val MEDIA3_CONTAINERS = listOf("mp4", "mkv", "webm", "ts", "mpegps", "flv", "avi", "ogg", "wav", "flac", "mp3", "aac", "amr")

private val VIDEO_CODECS = mapOf(
    "video/avc" to "h264", "video/hevc" to "hevc", "video/x-vnd.on2.vp8" to "vp8", "video/x-vnd.on2.vp9" to "vp9",
    "video/av01" to "av1", "video/mpeg2" to "mpeg2video", "video/mp4v-es" to "mpeg4", "video/3gpp" to "h263",
    "video/wvc1" to "vc1", "video/x-ms-wmv" to "wmv3",
)

private val AUDIO_CODECS = mapOf(
    "audio/mp4a-latm" to listOf("aac"), "audio/mpeg" to listOf("mp3"), "audio/mpeg-l2" to listOf("mp2"),
    "audio/ac3" to listOf("ac3"), "audio/eac3" to listOf("eac3"), "audio/eac3-joc" to listOf("eac3"),
    "audio/true-hd" to listOf("truehd"), "audio/vnd.dts" to listOf("dts"),
    "audio/vnd.dts.hd" to listOf("dts", "dtshd"), "audio/flac" to listOf("flac"), "audio/alac" to listOf("alac"),
    "audio/opus" to listOf("opus"), "audio/vorbis" to listOf("vorbis"),
)

// The profiles that carry ten bits, by codec (CodecProfileLevel values).
private val TEN_BIT_PROFILES = mapOf(
    "h264" to setOf(0x10),
    "hevc" to setOf(0x2, 0x1000, 0x2000),
    "vp9" to setOf(0x4, 0x8, 0x1000, 0x2000, 0x4000, 0x8000),
    "av1" to setOf(0x2, 0x1000, 0x2000),
)

// CodecProfileLevel's Dolby Vision constants to the profile numbers files are named by.
private val DOLBY_PROFILES = mapOf(0x10 to 4, 0x20 to 5, 0x80 to 7, 0x100 to 8, 0x200 to 9, 0x400 to 10)

/** The capability report a playback command carries to the core. */
fun deviceCapabilities(decoders: List<DecoderInfo>, hdrDisplay: Boolean): JsonObject = buildJsonObject {
    putJsonArray("containers") { MEDIA3_CONTAINERS.forEach { add(it) } }
    putJsonArray("video") {
        decoders.filter { it.mime.lowercase() in VIDEO_CODECS }
            .groupBy { VIDEO_CODECS.getValue(it.mime.lowercase()) }
            .toSortedMap()
            .forEach { (codec, all) ->
                val hardware = all.filter { it.hardware }
                val chosen = hardware.ifEmpty { all }
                // A software decoder reports sizes it could not keep up with.
                val width = chosen.maxOf { it.maxWidth }.let { if (hardware.isEmpty()) minOf(it, 1920) else it }
                val height = chosen.maxOf { it.maxHeight }.let { if (hardware.isEmpty()) minOf(it, 1088) else it }
                val tenBit = TEN_BIT_PROFILES[codec].orEmpty()
                addJsonObject {
                    put("codec", codec)
                    put("maxBitDepth", if (chosen.any { decoder -> decoder.profiles.any { it in tenBit } }) 10 else 8)
                    put("maxWidth", width)
                    put("maxHeight", height)
                }
            }
    }
    putJsonArray("audio") {
        val channels = sortedMapOf("pcm" to 8)  // Media3 plays PCM without a decoder.
        decoders.forEach { decoder ->
            AUDIO_CODECS[decoder.mime.lowercase()]?.forEach { codec ->
                // A Dolby Digital decoder takes 5.1 whatever it reports: the
                // format is 5.1. Quest 3 gives six channels from it (and twelve
                // from an object-audio E-AC-3 track), measured 2026-12.
                val count = if (codec == "ac3" || codec == "eac3") maxOf(decoder.maxChannels, 6) else decoder.maxChannels
                channels[codec] = maxOf(channels[codec] ?: 0, count)
            }
        }
        channels.forEach { (codec, maximum) -> addJsonObject { put("codec", codec); put("maxChannels", maximum) } }
    }
    putJsonArray("dolbyVision") {
        decoders.filter { it.mime.lowercase() == "video/dolby-vision" }
            .flatMap { it.profiles }.mapNotNull { DOLBY_PROFILES[it] }.toSortedSet().forEach { add(it) }
    }
    put("hdrDisplay", hdrDisplay)
}
