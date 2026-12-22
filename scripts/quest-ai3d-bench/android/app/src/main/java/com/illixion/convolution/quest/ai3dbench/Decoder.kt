package com.illixion.convolution.quest.ai3dbench

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.view.Surface
import java.io.File

/**
 * The hardware decoder into a Surface, looping the clip for ever. Frame k is the k-th frame it
 * puts out (presentation order). [pace] is called on the decoder thread with k and a function
 * that releases the frame to the surface with a timestamp; it may wait.
 */
class Decoder(
    private val file: File,
    private val fps: Int,
    private val surface: Surface,
    private val pace: (k: Long, render: (Long) -> Unit) -> Unit,
) {
    @Volatile private var running = true
    @Volatile var name = ""
        private set
    @Volatile var failure: String? = null
        private set
    private var thread: Thread? = null

    fun start() {
        thread = Thread({
            try { loop() } catch (error: InterruptedException) {
                // stopping
            } catch (error: Throwable) {
                if (running) failure = error.javaClass.simpleName + ": " + error.message?.take(300)
            }
        }, "decoder").apply { start() }
    }

    fun stop() {
        running = false
        thread?.interrupt()
        thread?.join(3000)
    }

    private fun loop() {
        val extractor = MediaExtractor()
        extractor.setDataSource(file.absolutePath)
        val track = (0 until extractor.trackCount).first { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)!!.startsWith("video/") }
        extractor.selectTrack(track)
        val format = extractor.getTrackFormat(track)
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        format.setInteger(MediaFormat.KEY_OPERATING_RATE, fps)
        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        try {
            codec.configure(format, surface, null, 0)
            codec.start()
            name = codec.name
            val info = MediaCodec.BufferInfo()
            var base = 0L
            var latest = 0L
            var output = 0L
            while (running) {
                while (running) {
                    val input = codec.dequeueInputBuffer(0)
                    if (input < 0) break
                    val buffer = codec.getInputBuffer(input)!!
                    var size = extractor.readSampleData(buffer, 0)
                    if (size < 0) {
                        base = latest + 1_000_000L / fps
                        extractor.seekTo(0, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                        size = extractor.readSampleData(buffer, 0)
                    }
                    val time = base + extractor.sampleTime
                    latest = maxOf(latest, time)
                    codec.queueInputBuffer(input, 0, size, time, 0)
                    extractor.advance()
                }
                val index = codec.dequeueOutputBuffer(info, 2_000)
                if (index >= 0) {
                    pace(output++) { nanos -> codec.releaseOutputBuffer(index, nanos) }
                }
            }
        } finally {
            runCatching { codec.stop() }
            codec.release()
            extractor.release()
        }
    }
}
