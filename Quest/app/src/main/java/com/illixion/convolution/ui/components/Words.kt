package com.illixion.convolution.ui.components

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.ConversionReason
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dStep
import com.illixion.convolution.ui.contracts.PlaybackInfoUi

/** Words for codes: the data layer and the contracts never carry sentences. */

fun clock(seconds: Double): String {
    val total = seconds.toLong().coerceAtLeast(0)
    val hours = total / 3600
    val minutes = (total % 3600) / 60
    val rest = (total % 60).toString().padStart(2, '0')
    return if (hours > 0) "$hours:${minutes.toString().padStart(2, '0')}:$rest" else "$minutes:$rest"
}

fun speedLabel(speed: Float): String =
    if (speed % 1f == 0f) "${speed.toInt()}×" else "${speed.toString().trimEnd('0').trimEnd('.')}×"

fun codecText(codec: String): String = when (codec.lowercase()) {
    "h264" -> "H.264"
    "hevc" -> "HEVC"
    "av1" -> "AV1"
    "vp9" -> "VP9"
    "eac3" -> "E-AC-3"
    "ac3" -> "AC-3"
    "truehd" -> "TrueHD"
    "mpeg2video" -> "MPEG-2"
    "mpeg4" -> "MPEG-4"
    else -> codec.uppercase()
}

/** Jellyfin's VideoRangeType as a short badge. */
fun rangeText(range: String): String = when {
    range.startsWith("DOVI", true) -> "DV"
    range.equals("HDR10Plus", true) -> "HDR10+"
    else -> range.uppercase()
}

fun resolutionText(width: Int, height: Int): String = when {
    width >= 7000 || height >= 4000 -> "8K"
    width >= 3800 || height >= 2000 -> "4K"
    width >= 2500 || height >= 1400 -> "1440p"
    width >= 1900 || height >= 1000 -> "1080p"
    width >= 1200 || height >= 700 -> "720p"
    height > 0 -> "${height}p"
    else -> ""
}

@Composable
fun channelsText(layout: String, channels: Int): String = when {
    layout.isNotEmpty() -> layout
    channels == 1 -> stringResource(R.string.common_mono)
    channels == 2 -> stringResource(R.string.common_stereo)
    channels == 6 -> "5.1"
    channels == 8 -> "7.1"
    channels <= 0 -> ""
    else -> stringResource(R.string.common_channels, channels.toString())
}

@Composable
fun methodText(method: StreamMethod, offline: Boolean = false): String = stringResource(when {
    offline -> R.string.common_route_downloaded
    method == StreamMethod.DirectPlay -> R.string.common_route_direct
    method == StreamMethod.Remux -> R.string.common_route_remux
    method == StreamMethod.AudioTranscode -> R.string.common_route_audio
    else -> R.string.common_route_video
})

@Composable
fun reasonText(reason: ConversionReason): String = stringResource(when (reason) {
    ConversionReason.Container -> R.string.common_reason_container
    ConversionReason.VideoCodec -> R.string.common_reason_video_codec
    ConversionReason.VideoBitDepth -> R.string.common_reason_bit_depth
    ConversionReason.VideoChroma -> R.string.common_reason_chroma
    ConversionReason.VideoSize -> R.string.common_reason_video_size
    ConversionReason.VideoRange -> R.string.common_reason_video_range
    ConversionReason.VideoNotRemuxable -> R.string.common_reason_video_remux
    ConversionReason.AudioCodec -> R.string.common_reason_audio_codec
    ConversionReason.AudioChannels -> R.string.common_reason_audio_channels
    ConversionReason.AudioExternal -> R.string.common_reason_audio_external
    ConversionReason.AudioNotRemuxable -> R.string.common_reason_audio_remux
    ConversionReason.BitrateCap -> R.string.common_reason_bitrate
    ConversionReason.AudioPreference -> R.string.common_reason_audio_format
    ConversionReason.SubtitleBurnIn -> R.string.common_reason_burn_in
    ConversionReason.PlaybackFailed -> R.string.common_reason_failed
    ConversionReason.SpatialVideo -> R.string.common_reason_spatial
    ConversionReason.Other -> R.string.common_reason_other
})

/** Null for a note this build has no words for. */
@Composable
fun noteText(note: PlaybackNote): String? = when (note) {
    PlaybackNote.ObjectAudioNotRendered -> R.string.common_note_objects
    PlaybackNote.DolbyVisionBaseLayer -> R.string.common_note_dv_base
    PlaybackNote.HdrOnSdrDisplay -> R.string.common_note_hdr_sdr
    PlaybackNote.HdrConvertedToSdr -> R.string.common_note_hdr_converted
    PlaybackNote.AudioLossy -> R.string.common_note_lossy
    PlaybackNote.AudioDownmixed -> R.string.common_note_downmix
    PlaybackNote.VideoDownscaled -> R.string.common_note_downscale
    PlaybackNote.VideoMayDownscale -> R.string.common_note_may_downscale
    PlaybackNote.AudioNetwork -> R.string.common_note_audio_network
    PlaybackNote.AudioFormatUnavailable -> R.string.common_note_audio_format
    PlaybackNote.Other -> null
}?.let { stringResource(it) }

@Composable
fun qualityText(quality: StreamQuality): String = when (quality) {
    StreamQuality.Auto -> stringResource(R.string.common_quality_auto)
    StreamQuality.Original -> stringResource(R.string.common_quality_original)
    else -> bitrateLabel(quality)
}

private fun bitrateLabel(quality: StreamQuality) = when (quality) {
    // A level is the video's bitrate alone: the picture keeps its size and the sound comes on top.
    StreamQuality.Mbps40 -> "40 Mbps"
    StreamQuality.Mbps30 -> "30 Mbps"
    StreamQuality.Mbps20 -> "20 Mbps"
    StreamQuality.Mbps10 -> "10 Mbps"
    StreamQuality.Mbps4 -> "4 Mbps"
    StreamQuality.Mbps1_5 -> "1.5 Mbps"
    StreamQuality.Auto, StreamQuality.Original -> ""
}

/** For words needed outside a composition. */
fun Context.qualityName(quality: StreamQuality): String = when (quality) {
    StreamQuality.Auto -> getString(R.string.common_quality_auto)
    StreamQuality.Original -> getString(R.string.common_quality_original)
    else -> bitrateLabel(quality)
}

/** The playback chip's short form: "Server converts the video · 1080p · HEVC". */
@Composable
fun infoLines(info: PlaybackInfoUi): List<String> {
    val route = methodText(info.method, info.offline)
    val video = info.video
    val audio = info.audio
    val picture = listOfNotNull(
        video?.let { resolutionText(it.width, it.height) }?.takeIf { it.isNotEmpty() },
        video?.codec?.takeIf { it.isNotEmpty() }?.let(::codecText),
        video?.range?.takeIf { it.isNotEmpty() && !it.equals("SDR", true) }?.let(::rangeText),
    ).joinToString(" · ")
    val sound = audio?.let {
        listOf(codecText(it.codec), channelsText("", it.channels)).filter(String::isNotEmpty).joinToString(" ")
    }.orEmpty()
    return listOf(route, listOf(picture, sound).filter(String::isNotEmpty).joinToString(" · "),
        info.reasons.firstOrNull()?.let { reasonText(it) }.orEmpty()).filter(String::isNotEmpty)
}

@Composable
fun ai3dStepText(step: Ai3dStep): String = stringResource(when (step) {
    Ai3dStep.DownloadingModel -> R.string.common_ai3d_step_download
    Ai3dStep.LoadingModel -> R.string.common_ai3d_step_model
    Ai3dStep.EstimatingDepth -> R.string.common_ai3d_step_depth
    Ai3dStep.WaitingForAnalysisComputer -> R.string.common_ai3d_step_computer
})

@Composable
fun ai3dReasonText(reason: Ai3dReason): String = stringResource(when (reason) {
    Ai3dReason.AlreadyStereo -> R.string.common_ai3d_already_stereo
    Ai3dReason.ImmersiveProjection -> R.string.common_ai3d_immersive
    Ai3dReason.HeadsetSoftware -> R.string.common_ai3d_headset_software
    Ai3dReason.NotYetForVideo -> R.string.common_ai3d_not_video
    Ai3dReason.ConvertedStream -> R.string.common_ai3d_converted
    Ai3dReason.NoAnalysisComputer -> R.string.common_ai3d_no_computer
    Ai3dReason.TooSlow -> R.string.common_ai3d_too_slow
    Ai3dReason.Failed -> R.string.common_ai3d_failed
    Ai3dReason.DownloadFailed -> R.string.common_ai3d_download_failed
    Ai3dReason.NotEnoughSpace -> R.string.common_ai3d_no_space
})
