package com.illixion.convolution

import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioRenderersTest {
    @Test fun flacHasRoomForAFrameOfTwentyFourBitSevenPointOne() {
        val worstFrame = 8 * 3 * 16384
        assertTrue(audioInputSize(MimeTypes.AUDIO_FLAC, Format.NO_VALUE) >= worstFrame)
    }

    @Test fun aLargerDeclaredSizeIsKept() {
        assertEquals(1_000_000, audioInputSize(MimeTypes.AUDIO_FLAC, 1_000_000))
    }

    @Test fun otherCodecsKeepTheirSize() {
        assertEquals(Format.NO_VALUE, audioInputSize(MimeTypes.AUDIO_AAC, Format.NO_VALUE))
        assertEquals(4096, audioInputSize(null, 4096))
    }
}
