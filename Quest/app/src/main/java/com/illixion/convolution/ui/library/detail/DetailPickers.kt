package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.StreamInfo
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.OptionRow
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.SoundFormatPicker
import com.illixion.convolution.ui.components.soundRows
import com.illixion.convolution.ui.components.channelsText
import com.illixion.convolution.ui.components.methodText
import com.illixion.convolution.ui.components.noteText
import com.illixion.convolution.ui.components.qualityText
import com.illixion.convolution.ui.components.reasonText
import java.util.Locale
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/**
 * The audio tracks: what each is, and what this headset does with it. Below
 * them, the kind of sound asked for, and why a kind isn't to be had.
 */
@Composable
internal fun AudioPanel(info: MediaInfo, chosen: Int?, format: AudioFormat, onSelect: (Int) -> Unit,
                        onFormat: (AudioFormat) -> Unit, onClose: () -> Unit) {
    val playing = playingTrack(info, chosen)?.index
    SidePanel("detail-audio", stringResource(R.string.common_audio), onClose) {
        info.audioTracks.forEachIndexed { position, track ->
            val facts = listOf(audioCodecLabel(track.codec, track.profile),
                channelsText(layoutName(track.layout, track.channels), track.channels), bitrateText(track.bitrate))
                .filter(String::isNotEmpty).joinToString(" · ")
            val lines = listOfNotNull(facts,
                stringResource(R.string.common_note_objects).takeIf { track.spatialFormat != null },
                stringResource(R.string.common_server_converts).takeIf { !track.supported })
            OptionRow(
                title = trackName(track.language, track.title,
                    stringResource(R.string.detail_track_number, (position + 1).toString())),
                subtitle = lines.joinToString("\n"), selected = track.index == playing,
                badges = listOfNotNull(stringResource(R.string.detail_default).takeIf { track.isDefault },
                    stringResource(R.string.common_object_audio).takeIf { track.spatialFormat != null }),
                onClick = { onSelect(track.index) }, modifier = Modifier.testTag("detail-audio-${track.index}"))
        }
        SectionHeader(stringResource(R.string.common_sound_format))
        SoundFormatPicker(soundRows(format, info.audioFormats, info.stream.audioFormatReason), onFormat, "detail-sound")
    }
}

/**
 * Off, then every subtitle track. Text tracks play on the headset; the others
 * stay listed with the reason, with the server's burn-in as a row of its own.
 */
@Composable
internal fun SubtitlePanel(info: MediaInfo, selected: Int, onSelect: (Int) -> Unit, onClose: () -> Unit) {
    SidePanel("detail-subtitles", stringResource(R.string.common_subtitles), onClose) {
        OptionRow(stringResource(R.string.common_subtitles_off), selected = selected == -1,
            onClick = { onSelect(-1) }, modifier = Modifier.testTag("detail-sub-off"))
        info.subtitles.forEachIndexed { position, track ->
            val name = trackName(track.language, track.title,
                stringResource(R.string.detail_track_number, (position + 1).toString()))
            val codec = subtitleCodecLabel(track.codec)
            val badges = listOfNotNull(stringResource(R.string.detail_forced).takeIf { track.forced })
            if (track.playable) {
                OptionRow(name, selected = selected == track.index, onClick = { onSelect(track.index) },
                    subtitle = codec.ifEmpty { null }, badges = badges,
                    modifier = Modifier.testTag("detail-sub-${track.index}"))
            } else {
                val reason = stringResource(if (track.burnIn) R.string.detail_picture_subtitle_reason
                    else R.string.detail_unknown_subtitle_reason)
                OptionRow(name, selected = false, onClick = {}, enabled = false, badges = badges,
                    subtitle = listOf(codec, reason).filter(String::isNotEmpty).joinToString(" · "),
                    modifier = Modifier.testTag("detail-sub-${track.index}"))
                if (track.burnIn) OptionRow(stringResource(R.string.detail_burn_in, name),
                    selected = selected == track.index, onClick = { onSelect(track.index) },
                    subtitle = stringResource(R.string.detail_burn_in_cost),
                    modifier = Modifier.testTag("detail-burn-${track.index}"))
            }
        }
    }
}

/** The quality levels, each saying what it costs on this file. */
@Composable
internal fun QualityPanel(info: MediaInfo, chosenAudio: Int?, selected: StreamQuality,
                          onSelect: (StreamQuality) -> Unit, onClose: () -> Unit) {
    val track = playingTrack(info, chosenAudio)
    SidePanel("detail-quality", stringResource(R.string.common_quality), onClose) {
        if (info.spatialVideo) Text(stringResource(R.string.detail_quality_spatial),
            style = UiSetTheme.typography.bodySmall)
        StreamQuality.entries.forEach { quality ->
            val level = info.levels.firstOrNull { it.quality == quality }
            val cost = if (info.spatialVideo || level == null) null else costText(qualityCost(level.stream, track))
            OptionRow(qualityText(quality), selected = quality == selected, onClick = { onSelect(quality) },
                subtitle = cost, modifier = Modifier.testTag("detail-quality-${quality.wire}"))
        }
    }
}

@Composable
private fun costText(cost: QualityCost): String {
    val codecs = listOfNotNull(cost.videoCodec, cost.audioCodec).joinToString(" + ")
    val base = if (codecs.isEmpty()) methodText(cost.method)
        else stringResource(R.string.detail_quality_converts, codecs)
    return when {
        cost.losesHdr && cost.losesObjects -> stringResource(R.string.detail_quality_loses_both, base)
        cost.losesHdr -> stringResource(R.string.detail_quality_loses_hdr, base)
        cost.losesObjects -> stringResource(R.string.detail_quality_loses_objects, base)
        else -> base
    }
}

/** Why the title would play this way, and what the file is. */
@Composable
internal fun InfoPanel(info: MediaInfo, stream: StreamInfo, playsAs: String, onClose: () -> Unit) {
    SidePanel("detail-info", stringResource(R.string.detail_info), onClose) {
        InfoSection(playsAs, listOfNotNull(stream.conversions()?.let {
            stringResource(R.string.common_info_converted_to, it)
        }))
        InfoSection(stringResource(R.string.common_info_why), stream.reasons.map { reasonText(it) })
        InfoSection(stringResource(R.string.common_info_notes), stream.notes.mapNotNull { noteText(it) })
        InfoSection(stringResource(R.string.detail_source), sourceLines(info))
    }
}

/** The file as it is on the server: nothing here says what is being played. */
@Composable
private fun sourceLines(info: MediaInfo): List<String> {
    val file = listOf(containerText(info.container), bitrateText(info.bitrate), sizeText(info.sizeBytes))
        .filter(String::isNotEmpty).joinToString(" · ")
    val lines = mutableListOf<String>()
    if (file.isNotEmpty()) lines += file
    info.video?.let { video ->
        val layout = when {
            info.spatialVideo -> stringResource(R.string.detail_layout_spatial)
            video.stereo.endsWith("SideBySide") -> stringResource(R.string.detail_layout_sbs)
            video.stereo.endsWith("TopAndBottom") -> stringResource(R.string.detail_layout_tb)
            video.stereo == "MVC" -> stringResource(R.string.detail_layout_mvc)
            else -> ""
        }
        val rate = if (video.frameRate > 0) stringResource(R.string.detail_fps,
            String.format(Locale.getDefault(), "%.3f", video.frameRate).trimEnd('0').trimEnd('.', ',')) else ""
        val range = rangeLabel(video.range, video.dolbyVisionProfile)
            .ifEmpty { if (video.range.equals("SDR", ignoreCase = true)) "SDR" else "" }
        lines += listOf(videoCodecLabel(video.codec, video.profile),
            if (video.width > 0) "${video.width}×${video.height}" else "",
            stringResource(R.string.detail_bit_depth, video.bitDepth.toString()), rate, range,
            bitrateText(video.bitrate), layout).filter(String::isNotEmpty).joinToString(" · ")
    }
    info.audioTracks.forEachIndexed { position, track ->
        val name = trackName(track.language, track.title,
            stringResource(R.string.detail_track_number, (position + 1).toString()))
        val rate = if (track.sampleRate > 0) stringResource(R.string.detail_khz,
            String.format(Locale.getDefault(), "%.1f", track.sampleRate / 1000.0).removeSuffix(".0").removeSuffix(",0"))
            else ""
        lines += listOfNotNull(name, audioCodecLabel(track.codec, track.profile),
            channelsText(layoutName(track.layout, track.channels), track.channels), rate, bitrateText(track.bitrate),
            stringResource(R.string.common_object_audio).takeIf { track.spatialFormat != null })
            .filter(String::isNotEmpty).joinToString(" · ")
    }
    if (info.subtitles.isNotEmpty()) lines += stringResource(R.string.detail_subtitle_count,
        info.subtitles.size.toString())
    return lines
}

@Composable
private fun InfoSection(title: String, lines: List<String>) {
    if (lines.isEmpty() && title.isEmpty()) return
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, style = UiSetTheme.typography.bodySmallStrong)
        lines.forEach { Text(it, style = UiSetTheme.typography.bodySmall) }
    }
}
