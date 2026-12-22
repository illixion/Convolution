package com.illixion.convolution.ui.components

import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AudioFormatChoice
import com.illixion.convolution.data.AudioFormatReason
import com.illixion.convolution.data.AudioStreamInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SoundFormatTest {
    @Test fun withNoTitleOnlyObjectAudioIsOut() {
        val rows = soundRows(AudioFormat.Automatic, emptyList())
        assertEquals(AudioFormat.entries.toList(), rows.map { it.format })
        assertEquals(AudioFormatReason.NoObjectRenderer, rows.first { it.format == AudioFormat.ObjectAudio }.unavailable)
        assertEquals(1, rows.count { it.unavailable != null })
    }

    @Test fun theTitlesAnswerWins() {
        val stream = AudioStreamInfo(1, "truehd", "", 8, true, "flac", 8, 4_000_000)
        val rows = soundRows(AudioFormat.Lossless, listOf(
            AudioFormatChoice(AudioFormat.ObjectAudio, AudioFormatReason.NoObjects, null),
            AudioFormatChoice(AudioFormat.Lossless, null, stream),
        ))
        val lossless = rows.first { it.format == AudioFormat.Lossless }
        assertEquals(true, lossless.selected)
        assertNull(lossless.unavailable)
        assertEquals(stream, lossless.stream)
        assertEquals(AudioFormatReason.NoObjects, rows.first { it.format == AudioFormat.ObjectAudio }.unavailable)
    }

    @Test fun theStreamsReasonShowsOnTheChosenRowOnly() {
        val rows = soundRows(AudioFormat.Lossless, emptyList(), AudioFormatReason.Network)
        assertEquals(AudioFormatReason.Network, rows.first { it.format == AudioFormat.Lossless }.unavailable)
        assertNull(rows.first { it.format == AudioFormat.Compressed }.unavailable)
    }

    @Test fun bitratesRead() {
        assertEquals("640 kbps", soundBitrate(640_000))
        assertEquals("4.2 Mbps", soundBitrate(4_200_000))
        assertEquals("", soundBitrate(null))
        assertEquals("", soundBitrate(0))
    }
}
