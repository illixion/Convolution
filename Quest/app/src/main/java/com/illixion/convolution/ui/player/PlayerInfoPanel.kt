package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioTrack
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.SourceVideo
import com.illixion.convolution.data.TranscodingInfo
import com.illixion.convolution.ui.components.InfoSection
import com.illixion.convolution.ui.components.channelsText
import com.illixion.convolution.ui.components.codecText
import com.illixion.convolution.ui.components.methodText
import com.illixion.convolution.ui.components.noteText
import com.illixion.convolution.ui.components.rangeText
import com.illixion.convolution.ui.components.reasonText
import java.util.Locale

/**
 * The file, what the server sends of it and what the headset shows, kept
 * apart. Only what is known is written: the player doesn't report the decoder
 * or the audio output, so neither is guessed.
 */
@Composable
fun ColumnScope.PlayerInfo(state: PlayerViewState) {
    val now = state.now ?: return
    val stream = now.stream
    InfoSection(methodText(stream.method, now.offline), listOfNotNull(stream.conversions()?.let {
        stringResource(R.string.common_info_converted_to, it)
    }))
    InfoSection(stringResource(R.string.common_info_why), stream.reasons.map { reasonText(it) })
    InfoSection(stringResource(R.string.common_info_notes), stream.notes.mapNotNull { noteText(it) })
    InfoSection(stringResource(R.string.player_file), fileLines(state.info, state))
    val sent = sent(now)
    InfoSection(stringResource(R.string.player_sent), listOf(
        if (sent.videoConverted) stringResource(R.string.player_picture_converted,
            listOf(codecText(sent.videoCodec), stringResource(R.string.player_up_to, sent.width.toString(),
                sent.height.toString())).joinToString(" · "))
        else stringResource(R.string.player_picture_unchanged),
        if (sent.audioConverted) stringResource(R.string.player_sound_converted,
            soundText(sent.audioCodec, sent.audioChannels))
        else stringResource(R.string.player_sound_unchanged),
    ).takeUnless { now.offline }.orEmpty())
    val decoded = state.decoded?.takeIf { it.ready && it.width > 0 }
    InfoSection(stringResource(R.string.player_playing), listOfNotNull(
        decoded?.let { stringResource(R.string.player_decoded, "${it.width}×${it.height}") }
            ?: stringResource(R.string.player_no_frame),
        presentationText(state.packing),
        stringResource(R.string.player_speed_line, com.illixion.convolution.ui.components.speedLabel(state.speed))
            .takeIf { state.speed != 1f },
        stringResource(R.string.player_audio_output_unknown),
    ))
    InfoSection(stringResource(R.string.player_server), state.transcoding?.let { serverLines(it) }.orEmpty())
}

/** The source as the server describes the file; the stream's own facts until that has arrived. */
@Composable
private fun fileLines(info: MediaInfo?, state: PlayerViewState): List<String> {
    val now = state.now ?: return emptyList()
    if (info == null) {
        val video = now.stream.video
        val audio = now.stream.audio
        return listOfNotNull(
            video?.let {
                listOf(codecText(it.codec), "${it.width}×${it.height}",
                    stringResource(R.string.player_bit_depth, it.bitDepth.toString()), rangeText(it.range))
                    .filter(String::isNotEmpty).joinToString(" · ")
            },
            audio?.let { soundText(it.codec, it.channels) },
        )
    }
    val lines = mutableListOf<String>()
    listOf(
        info.container.uppercase(Locale.ROOT),
        when {
            info.sizeBytes >= 100_000_000 -> stringResource(R.string.player_size_gb,
                String.format(Locale.ROOT, "%.1f", info.sizeBytes / 1e9))
            info.sizeBytes > 0 -> stringResource(R.string.player_size_mb,
                String.format(Locale.ROOT, "%.1f", info.sizeBytes / 1e6))
            else -> ""
        },
        if (info.bitrate > 0) stringResource(R.string.player_mbps,
            String.format(Locale.ROOT, "%.1f", info.bitrate / 1e6)) else "",
    ).filter(String::isNotEmpty).joinToString(" · ").takeIf { it.isNotEmpty() }?.let(lines::add)
    info.video?.let { lines += pictureLine(it) }
    info.audioTracks.forEach { track -> lines += trackLine(track, track.index == now.audioIndex) }
    return lines
}

@Composable
private fun pictureLine(video: SourceVideo): String = listOf(
    listOf(codecText(video.codec), video.profile).filter(String::isNotEmpty).joinToString(" "),
    "${video.width}×${video.height}",
    stringResource(R.string.player_bit_depth, video.bitDepth.toString()),
    if (video.frameRate > 0) stringResource(R.string.player_fps, frameRateText(video.frameRate)) else "",
    rangeText(video.range) + (video.dolbyVisionProfile?.let { " " + stringResource(R.string.player_dv_profile, it.toString()) }
        ?: ""),
    if (video.stereo != "Mono") "3D (${video.stereo})" else "",
).filter(String::isNotEmpty).joinToString(" · ")

@Composable
private fun trackLine(track: AudioTrack, selected: Boolean): String {
    val details = listOf(
        codecText(track.codec),
        // A branded profile only repeats the codec and the object audio said here.
        track.profile.takeIf { plainName(it) == it }.orEmpty(),
        channelsText(track.layout, track.channels),
        if (track.sampleRate > 0) stringResource(R.string.player_khz, (track.sampleRate / 1000.0).let {
            if (it % 1.0 == 0.0) it.toInt().toString() else it.toString() }) else "",
        if (track.bitrate > 0) stringResource(R.string.player_kbps, (track.bitrate / 1000).toString()) else "",
        if (track.spatialFormat != null) stringResource(R.string.common_object_audio) else "",
        if (selected) stringResource(R.string.player_selected) else "",
    ).filter(String::isNotEmpty).joinToString(" · ")
    // "und" is the container saying it doesn't know.
    return listOf(track.language.takeIf { it != "und" }.orEmpty(), details).filter(String::isNotEmpty).joinToString(": ")
}

/** What the server says it is doing with this stream. */
@Composable
private fun serverLines(info: TranscodingInfo): List<String> = listOfNotNull(
    if (info.videoDirect) stringResource(R.string.player_server_video_copied)
    else stringResource(R.string.player_server_video_converted, listOf(codecText(info.videoCodec),
        if (info.width > 0) "${info.width}×${info.height}" else "").filter(String::isNotEmpty).joinToString(" ")),
    if (info.audioDirect) stringResource(R.string.player_server_audio_copied)
    else stringResource(R.string.player_server_audio_converted, soundText(info.audioCodec, info.audioChannels)),
    if (info.bitrate > 0) stringResource(R.string.player_mbps,
        String.format(Locale.ROOT, "%.1f", info.bitrate / 1e6)) else null,
    stringResource(R.string.player_server_software).takeIf { !info.videoDirect && info.hardware == "none" },
    info.reasons.takeIf { it.isNotEmpty() }?.let { codes ->
        stringResource(R.string.player_server_reasons, codes.joinToString(", ") { spaced(it) })
    },
)

/** Jellyfin's "ContainerBitrateExceedsLimit" as words. */
internal fun spaced(code: String): String = code.replace(Regex("(?<=[a-z])(?=[A-Z])"), " ")
