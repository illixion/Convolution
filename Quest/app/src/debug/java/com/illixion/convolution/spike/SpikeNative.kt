package com.illixion.convolution.spike

/** The spike's native engine (app/src/debug/cpp/objectaudio/engine_android.cpp). */
object SpikeNative {
    /** False when the APK was built without Quest/objectaudio/fetch-deps.sh. */
    val available: Boolean by lazy {
        runCatching { System.loadLibrary("phonon"); System.loadLibrary("convolution_objaudio") }.isSuccess
    }

    external fun createClip(rate: Int, segmentFrames: Long, startFrame: Long, loopFrames: Long, ids: IntArray,
                            channels: IntArray, beds: BooleanArray, groups: Array<IntArray>, segments: Int): Long
    external fun setSegmentAudio(clip: Long, segment: Int, flac: Array<ByteArray>?, bundle: ByteArray?)
    external fun setSegmentTrack(clip: Long, segment: Int, element: Int, t: LongArray, ramp: LongArray,
                                 gain: FloatArray, pos: FloatArray)
    external fun start(clip: Long, sources: Int, block: Int, bufferBlocks: Int, bilinear: Boolean): Long
    external fun stop(engine: Long)
    external fun setPlaying(engine: Long, playing: Boolean)
    external fun seek(engine: Long, mediaUs: Long)
    external fun mediaUsAt(engine: Long, nanoTime: Long): Long
    external fun setPose(engine: Long, head: FloatArray, anchor: FloatArray)
    external fun stats(engine: Long): String
}
