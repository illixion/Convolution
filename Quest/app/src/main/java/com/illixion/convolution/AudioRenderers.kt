package com.illixion.convolution

import android.content.Context
import android.os.Handler
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.MediaCodecAudioRenderer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector

/**
 * The FLAC decoder's default input buffer (32 KB) is smaller than a frame of 24-bit
 * 7.1, which the server makes of TrueHD: playback stopped after a few seconds with
 * error 1004. 8 channels of 24 bits in a 16384-sample block is 393 KB at worst.
 */
internal const val FLAC_INPUT_BYTES = 512 * 1024

internal fun audioInputSize(mimeType: String?, declared: Int): Int =
    if (mimeType == MimeTypes.AUDIO_FLAC) maxOf(declared, FLAC_INPUT_BYTES) else declared

/** The default renderers, with room in the audio decoder for large lossless frames. */
@OptIn(UnstableApi::class)
class ConvolutionRenderersFactory(context: Context) : DefaultRenderersFactory(context) {
    override fun buildAudioRenderers(
        context: Context, extensionRendererMode: Int, mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean, audioSink: AudioSink, eventHandler: Handler,
        eventListener: AudioRendererEventListener, out: ArrayList<Renderer>,
    ) {
        out.add(object : MediaCodecAudioRenderer(context, codecAdapterFactory, mediaCodecSelector,
            enableDecoderFallback, eventHandler, eventListener, audioSink) {
            override fun getCodecMaxInputSize(codecInfo: MediaCodecInfo, format: Format, streamFormats: Array<Format>): Int =
                audioInputSize(format.sampleMimeType, super.getCodecMaxInputSize(codecInfo, format, streamFormats))
        })
    }
}
