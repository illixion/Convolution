package com.illixion.convolution.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AudioFormatChoice
import com.illixion.convolution.data.AudioFormatReason
import com.illixion.convolution.data.AudioStreamInfo
import java.util.Locale

/** A line of the sound format picker. */
data class SoundRow(
    val format: AudioFormat,
    val selected: Boolean,
    /** Why it can't be had here; null when it can. */
    val unavailable: AudioFormatReason?,
    /** What it would send, when a title is known. */
    val stream: AudioStreamInfo?,
)

/**
 * The formats in order. [choices] is what the planner said for one title, and
 * is empty where there is no title: then only object audio is known to be out,
 * as this headset renders no objects. [streamReason] is why the [selected] one
 * isn't what plays, where the planner found that out only for the stream.
 */
fun soundRows(
    selected: AudioFormat,
    choices: List<AudioFormatChoice>,
    streamReason: AudioFormatReason? = null,
): List<SoundRow> = AudioFormat.entries.map { format ->
    val choice = choices.firstOrNull { it.format == format }
    val chosen = format == selected
    val reason = choice?.reason
        ?: AudioFormatReason.NoObjectRenderer.takeIf { choice == null && format == AudioFormat.ObjectAudio }
        ?: streamReason.takeIf { chosen }
    SoundRow(format, chosen, reason, choice?.stream)
}

@Composable
fun soundFormatName(format: AudioFormat): String = stringResource(when (format) {
    AudioFormat.Automatic -> R.string.common_sound_automatic
    AudioFormat.ObjectAudio -> R.string.common_object_audio
    AudioFormat.Lossless -> R.string.common_sound_lossless
    AudioFormat.Compressed -> R.string.common_sound_compressed
    AudioFormat.Surround -> R.string.common_sound_surround
})

@Composable
fun soundFormatSummary(format: AudioFormat): String = stringResource(when (format) {
    AudioFormat.Automatic -> R.string.common_sound_automatic_summary
    AudioFormat.ObjectAudio -> R.string.common_sound_object_summary
    AudioFormat.Lossless -> R.string.common_sound_lossless_summary
    AudioFormat.Compressed -> R.string.common_sound_compressed_summary
    AudioFormat.Surround -> R.string.common_sound_surround_summary
})

@Composable
fun soundFormatReasonText(reason: AudioFormatReason): String = stringResource(when (reason) {
    AudioFormatReason.NoObjectRenderer -> R.string.common_sound_reason_no_renderer
    AudioFormatReason.NoObjects -> R.string.common_sound_reason_no_objects
    AudioFormatReason.SourceIsLossy -> R.string.common_sound_reason_lossy
    AudioFormatReason.SourceIsStereo -> R.string.common_sound_reason_stereo
    AudioFormatReason.NoDecoder -> R.string.common_sound_reason_decoder
    AudioFormatReason.TrackPicked -> R.string.common_sound_reason_track
    AudioFormatReason.Network -> R.string.common_sound_reason_network
    AudioFormatReason.Other -> R.string.common_sound_reason_other
})

/** "640 kbps" or "4.2 Mbps"; "" when not known. */
fun soundBitrate(bitsPerSecond: Int?): String = when {
    bitsPerSecond == null || bitsPerSecond <= 0 -> ""
    bitsPerSecond >= 1_000_000 -> String.format(Locale.US, "%.1f Mbps", bitsPerSecond / 1_000_000.0)
    else -> "${bitsPerSecond / 1000} kbps"
}

/** "As in the file: E-AC-3 5.1 · 640 kbps", or what the server converts it to. */
@Composable
fun soundStreamText(stream: AudioStreamInfo): String {
    val codec = if (stream.converted) stream.targetCodec ?: stream.codec else stream.codec
    val channels = if (stream.converted) stream.targetChannels ?: stream.channels else stream.channels
    val sound = listOf(codecText(codec), channelsText("", channels)).filter(String::isNotEmpty).joinToString(" ")
    val line = stringResource(
        if (stream.converted) R.string.common_sound_converted else R.string.common_sound_as_file, sound)
    return listOf(line, soundBitrate(stream.bitrate)).filter(String::isNotEmpty).joinToString(" · ")
}

/** An [OptionRow] per format, saying what it sends or why it can't. */
@Composable
fun SoundFormatPicker(rows: List<SoundRow>, onSelect: (AudioFormat) -> Unit, tag: String) {
    rows.forEach { row ->
        val reason = row.unavailable?.let { soundFormatReasonText(it) }
        val subtitle = when {
            reason != null && row.selected -> stringResource(R.string.common_sound_fallback, reason)
            reason != null -> reason
            row.stream != null -> soundStreamText(row.stream)
            else -> soundFormatSummary(row.format)
        }
        OptionRow(soundFormatName(row.format), selected = row.selected, onClick = { onSelect(row.format) },
            subtitle = subtitle, enabled = row.unavailable == null,
            modifier = Modifier.testTag("$tag-${row.format.wire}"))
    }
}
