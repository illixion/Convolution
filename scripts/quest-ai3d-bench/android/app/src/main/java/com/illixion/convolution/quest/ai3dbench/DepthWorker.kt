package com.illixion.convolution.quest.ai3dbench

import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch

/**
 * The inference thread: always takes the newest frame it was given (one waiting at most, the
 * rest are dropped), converts it to the model's input, runs, and turns the output into the 8-bit
 * map the warp takes (per frame, scaled to its own range).
 */
class DepthWorker(private val file: File, private val cache: File, private val priority: String, val width: Int, val height: Int) {
    class Result(val k: Long, val depth: ByteBuffer, val published: Long, val convertMs: Double, val inferMs: Double, val postMs: Double)
    private class Request(val k: Long, val rgba: ByteArray)

    val results = ConcurrentLinkedQueue<Result>()
    var onResult: () -> Unit = {}
    @Volatile var replaced = 0
        private set
    @Volatile var failure: String? = null
        private set
    var loadMs = 0.0
        private set
    private val lock = Object()
    private var pending: Request? = null
    private val free = ArrayDeque<ByteArray>()
    @Volatile private var running = true
    private var thread: Thread? = null

    /** A buffer for one frame's RGBA pixels at the model's size. */
    fun buffer(): ByteArray = synchronized(free) { free.removeLastOrNull() } ?: ByteArray(width * height * 4)

    private fun recycle(bytes: ByteArray) = synchronized(free) { free.add(bytes) }

    fun start() {
        val ready = CountDownLatch(1)
        thread = Thread({
            try {
                val started = System.nanoTime()
                Model(file, cache, file.nameWithoutExtension + "-" + priority, "gpu", priority).use { model ->
                    model.run(FloatArray(width * height * 3))   // the first run builds programs
                    loadMs = (System.nanoTime() - started) / 1e6
                    ready.countDown()
                    loop(model)
                }
            } catch (error: Throwable) {
                failure = error.javaClass.simpleName + ": " + error.message?.take(300)
            } finally {
                ready.countDown()
            }
        }, "depth").apply { start() }
        ready.await()
    }

    fun submit(k: Long, rgba: ByteArray) = synchronized(lock) {
        pending?.let { recycle(it.rgba); replaced++ }
        pending = Request(k, rgba)
        lock.notifyAll()
    }

    fun stop() {
        running = false
        synchronized(lock) { lock.notifyAll() }
        thread?.join(5000)
    }

    private fun loop(model: Model) {
        val input = FloatArray(width * height * 3)
        val lut = FloatArray(256) { it / 255f }
        val ring = Array(16) { ByteBuffer.allocateDirect(width * height) }
        var made = 0
        while (running) {
            val request = synchronized(lock) {
                while (pending == null && running) lock.wait(100)
                pending.also { pending = null }
            } ?: continue
            val start = System.nanoTime()
            val source = request.rgba
            var i = 0
            var o = 0
            while (o < input.size) {
                input[o] = lut[source[i].toInt() and 255]
                input[o + 1] = lut[source[i + 1].toInt() and 255]
                input[o + 2] = lut[source[i + 2].toInt() and 255]
                o += 3
                i += 4
            }
            recycle(source)
            val converted = System.nanoTime()
            val output = model.run(input)
            val inferred = System.nanoTime()
            var low = Float.POSITIVE_INFINITY
            var high = Float.NEGATIVE_INFINITY
            for (v in output) { if (v < low) low = v; if (v > high) high = v }
            val scale = if (high > low) 255f / (high - low) else 0f
            val map = ring[made++ % ring.size]
            map.clear()
            for (v in output) map.put(((v - low) * scale + 0.5f).toInt().toByte())
            map.rewind()
            val done = System.nanoTime()
            results.add(Result(request.k, map, done, (converted - start) / 1e6, (inferred - converted) / 1e6, (done - inferred) / 1e6))
            onResult()
        }
    }
}
