package com.illixion.convolution.quest.ai3dbench

import android.content.Context
import android.graphics.SurfaceTexture
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.view.Surface
import com.illixion.convolution.AnalysisTrackStream
import com.illixion.convolution.DepthWarpPass
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.ceil
import kotlin.math.roundToLong

/** A frame's done-on-the-GPU time beyond this, after its display time, misses a 72 Hz refresh. */
private const val LATE_MS = 1000.0 / 72

/**
 * The whole chain the player would run for on-device AI 3D, paced like Media3: the decoder hands
 * each frame to a SurfaceTexture leadMs before its display time; this thread copies it into an RGBA
 * texture; for the frames that get depth it shrinks the copy to the model's input, reads it back and
 * hands it to the inference thread; at each frame's display time it draws both eyes with the app's
 * DepthWarpPass using the newest depth map of this or an earlier frame.
 */
class Chain(
    private val context: Context,
    private val cfg: Config,
    private val window: Surface?,
    private val windowGone: () -> Boolean,
    private val report: (JSONObject) -> Unit,
) {
    private val lock = Object()
    private val available = AtomicInteger()

    private class Slot(val texture: Int, val framebuffer: Int) { var k = -1L }
    private class Pending(val sync: Long, val k: Long, val pbo: Int, val issued: Long)

    private class Tally {
        var shown = 0; var skipped = 0; var decodeLate = 0; var late = 0
        var age0 = 0; var age1 = 0; var age2 = 0; var age3 = 0; var noDepth = 0
        var own = 0; var ownCurrent = 0; var maps = 0
        val arrival = Stats(); val prep = Stats(); val warp = Stats(); val readback = Stats()
        val convert = Stats(); val infer = Stats(); val post = Stats(); val ready = Stats(); val done = Stats()
        /** Depth maps made, as (frame, ms from that frame's arrival to its map). */
        val made = ArrayList<Pair<Long, Double>>()

        fun put(row: JSONObject, seconds: Double) {
            val drawn = (shown + skipped).coerceAtLeast(1)
            row.put("shown", shown).put("skipped", skipped).put("decode_late", decodeLate)
                .put("age0", age0).put("age1", age1).put("age2", age2).put("age3plus", age3).put("no_depth", noDepth)
                .put("current_pct", if (own > 0) 100.0 * ownCurrent / own else 0.0)
                .put("stale_pct", 100.0 * (age2 + age3 + noDepth) / drawn)
                .put("skip_pct", 100.0 * skipped / drawn)
                .put("late_pct", 100.0 * late / shown.coerceAtLeast(1))
                .put("decode_late_pct", 100.0 * decodeLate / drawn)
                .put("shown_fps", shown / seconds)
                .put("maps_per_s", maps / seconds)
            arrival.put(row, "arrival_ms"); prep.put(row, "prep_gpu_ms"); warp.put(row, "warp_gpu_ms")
            readback.put(row, "readback_ms"); convert.put(row, "convert_ms"); infer.put(row, "infer_ms")
            post.put(row, "post_ms"); ready.put(row, "ready_ms"); done.put(row, "done_ms")
        }
    }

    fun run(data: File, clips: File) {
        Egl(window).use { egl -> drive(egl, data, clips) }
    }

    /**
     * What the share of stale frames would be had the decoder handed frames over [leadMs] before
     * their display time: the same maps with the same delays after arrival.
     */
    private fun staleAt(made: List<Pair<Long, Double>>, first: Long, end: Long, periodMs: Double, leadMs: Double): Double {
        val sorted = made.sortedBy { it.first }
        var stale = 0
        var newest = -1
        var index = 0
        val waiting = ArrayList<Pair<Long, Double>>()
        for (n in first until end) {
            val now = n * periodMs
            while (index < sorted.size && sorted[index].first <= n) { waiting.add(sorted[index]); index++ }
            var best = -1L
            val ready = waiting.filter { it.first * periodMs - leadMs + it.second <= now }
            for (map in ready) if (map.first > best) best = map.first
            waiting.removeAll { it.first < best }
            if (best < 0 || n - best >= 2) stale++
        }
        return 100.0 * stale / (end - first).coerceAtLeast(1)
    }

    private fun describe(row: JSONObject) = row.put("res", cfg.res).put("fps", cfg.fps).put("every", cfg.every)
        .put("depth", cfg.depth).put("eye", cfg.eye).put("priority", cfg.priority).put("lead_ms", cfg.leadMs)
        .put("seconds", cfg.seconds)

    private fun drive(egl: Egl, data: File, clips: File) {
        val width = cfg.width
        val height = cfg.height
        val (eyeW, eyeH) = cfg.eyeSize
        val oes = Gl.oesTexture()
        val frames = HandlerThread("frames").apply { start() }
        val surfaceTexture = SurfaceTexture(oes)
        surfaceTexture.setDefaultBufferSize(width, height)
        surfaceTexture.setOnFrameAvailableListener({
            available.incrementAndGet()
            synchronized(lock) { lock.notifyAll() }
        }, Handler(frames.looper))
        val input = Surface(surfaceTexture)

        val names = IntArray(1)
        GLES30.glGenVertexArrays(1, names, 0)
        val triangle = names[0]
        val copy = Gl.program(context, "fullscreen.vert", "copy_oes.frag")
        val copyFrame = GLES30.glGetUniformLocation(copy, "frame")
        val copyTransform = GLES30.glGetUniformLocation(copy, "textureTransform")

        // Room for every frame the decoder can be ahead by.
        val slots = Array(ceil(cfg.leadMs * cfg.fps / 1000).toInt() + 4) {
            val texture = Gl.texture(width, height)
            Slot(texture, Gl.framebuffer(texture))
        }

        val depthSize = cfg.depthSize
        var down = 0
        var inputFramebuffer = 0
        var pbos = IntArray(0)
        if (depthSize != null) {
            val (dw, dh) = depthSize
            down = Gl.program(context, "fullscreen.vert", "bench_downscale.frag")
            GLES30.glUseProgram(down)
            GLES30.glUniform1i(GLES30.glGetUniformLocation(down, "frame"), 0)
            GLES30.glUniform2f(GLES30.glGetUniformLocation(down, "footprint"), 1f / dw, 1f / dh)
            // Bilinear taps cover two texels each: enough taps to average the whole footprint, at most 4.
            GLES30.glUniform1i(GLES30.glGetUniformLocation(down, "taps"), ceil(width / dw / 2.0).toInt().coerceIn(1, 4))
            inputFramebuffer = Gl.framebuffer(Gl.texture(dw, dh))
            pbos = IntArray(8)
            GLES30.glGenBuffers(pbos.size, pbos, 0)
            for (pbo in pbos) {
                GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, pbo)
                GLES30.glBufferData(GLES30.GL_PIXEL_PACK_BUFFER, dw * dh * 4, null, GLES30.GL_STREAM_READ)
            }
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        }
        val freePbos = ArrayDeque(pbos.toList())

        var offscreen = 0
        fun makeOffscreen() {
            offscreen = Gl.framebuffer(Gl.texture(eyeW * 2, eyeH), eyeW * 2 to eyeH)
        }
        if (!egl.hasWindow) makeOffscreen()
        val windowSize = if (egl.hasWindow) egl.windowSize() else 0 to 0
        var surfaceLost = false

        val warp = DepthWarpPass(context)
        // A flat map until the first depth arrives (and for depth=none): the same mesh and fill cost.
        val flat = ByteBuffer.allocateDirect(16 * 16)
        repeat(16 * 16) { flat.put(128.toByte()) }
        flat.rewind()
        warp.setDepth(AnalysisTrackStream.Depth(16, 16, 1f / 255f, 0f, flat))

        val worker = depthSize?.let { (dw, dh) ->
            DepthWorker(File(data, "dav2s_${dw}x$dh.tflite"), File(context.cacheDir, "gpu-programs"), cfg.priority, dw, dh)
                .also { w -> w.onResult = { synchronized(lock) { lock.notifyAll() } }; w.start() }
        }
        worker?.failure?.let { error("depth model: $it") }

        val timers = GpuTimer(Gl.extensions().contains("GL_EXT_disjoint_timer_query"))
        val period = 1e9 / cfg.fps
        val lead = (cfg.leadMs * 1e6).toLong()
        val t0 = System.nanoTime() + 1_000_000_000L
        fun due(k: Long) = t0 + (k * period).toLong()
        val decoder = Decoder(File(clips, cfg.clip), cfg.fps, input) { k, render ->
            while (true) {
                val wait = due(k) - lead - System.nanoTime()
                if (wait <= 0) break
                Thread.sleep(wait / 1_000_000, (wait % 1_000_000).toInt())
            }
            render(due(k))
        }

        val first = ceil(cfg.warmup * cfg.fps).toLong()
        val end = first + ceil(cfg.seconds * cfg.fps).toLong()
        var total = Tally()
        var span = Tally()                       // since the last progress row
        var spanStart = Long.MIN_VALUE
        val spanRows = cfg.seconds > 30
        var next = 0L
        var lateMarked = -1L
        val arrivals = HashMap<Long, Long>()
        val depths = sortedMapOf<Long, DepthWorker.Result>()
        var uploaded = -1L
        val reads = ArrayDeque<Pending>()
        val draws = ArrayDeque<Pending>()
        val matrix = FloatArray(16)
        val dumpDir = File(context.filesDir, "dump").apply { if (cfg.dump) { deleteRecursively(); mkdirs() } }
        var dumpedInput = !cfg.dump
        var dumpedEyes = !cfg.dump
        var cpuStart = 0L
        var wallStart = 0L
        var replacedStart = 0
        var peakHeadroom = 0.0
        var peakStatus = 0
        var lastThermal = 0L

        fun measured(k: Long) = k >= first && k < end
        fun both(k: Long, action: (Tally) -> Unit) { if (measured(k)) { action(total); action(span) } }
        fun note(row: JSONObject) {
            peakHeadroom = maxOf(peakHeadroom, row.optDouble("headroom", 0.0).let { if (it.isNaN()) 0.0 else it })
            peakStatus = maxOf(peakStatus, row.optInt("thermal_status"))
        }

        decoder.start()
        val deadline = due(end) + 8_000_000_000L
        try {
            while (next < end && System.nanoTime() < deadline) {
                var progressed = false

                // 1. Decoded frames: copy into a slot; shrink and read back those that get depth.
                while (available.get() > 0) {
                    available.decrementAndGet()
                    surfaceTexture.updateTexImage()
                    val arrived = System.nanoTime()
                    val k = ((surfaceTexture.timestamp - t0) / period).roundToLong()
                    surfaceTexture.getTransformMatrix(matrix)
                    val slot = slots[Math.floorMod(k, slots.size.toLong()).toInt()]
                    timers.begin(if (measured(k)) listOf(total.prep, span.prep) else emptyList())
                    GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, slot.framebuffer)
                    GLES30.glViewport(0, 0, width, height)
                    GLES30.glUseProgram(copy)
                    GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
                    GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oes)
                    GLES30.glUniform1i(copyFrame, 0)
                    GLES30.glUniformMatrix4fv(copyTransform, 1, false, matrix, 0)
                    GLES30.glBindVertexArray(triangle)
                    GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
                    slot.k = k
                    arrivals[k] = arrived
                    arrivals.remove(k - 64)
                    if (worker != null && k % cfg.every == 0L) {
                        val pbo = freePbos.removeFirstOrNull()
                        if (pbo != null) {
                            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, inputFramebuffer)
                            GLES30.glViewport(0, 0, worker.width, worker.height)
                            GLES30.glUseProgram(down)
                            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, slot.texture)
                            GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
                            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, pbo)
                            GLES30.glReadPixels(0, 0, worker.width, worker.height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, 0)
                            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
                            reads.add(Pending(Gl.fence(), k, pbo, System.nanoTime()))
                        }
                    }
                    timers.end()
                    GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
                    GLES30.glFlush()
                    both(k) { it.arrival.add((arrived - (due(k) - lead)) / 1e6) }
                    progressed = true
                }

                // 2. Finished read-backs go to the inference thread.
                while (worker != null && reads.isNotEmpty() && Gl.signaled(reads.first().sync)) {
                    val read = reads.removeFirst()
                    GLES30.glDeleteSync(read.sync)
                    GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, read.pbo)
                    val size = worker.width * worker.height * 4
                    val mapped = GLES30.glMapBufferRange(GLES30.GL_PIXEL_PACK_BUFFER, 0, size, GLES30.GL_MAP_READ_BIT) as ByteBuffer
                    val bytes = worker.buffer()
                    mapped.get(bytes)
                    GLES30.glUnmapBuffer(GLES30.GL_PIXEL_PACK_BUFFER)
                    GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
                    freePbos.add(read.pbo)
                    if (!dumpedInput && read.k >= first) {
                        File(dumpDir, "input_${worker.width}x${worker.height}.rgba").writeBytes(bytes)
                        dumpedInput = true
                    }
                    worker.submit(read.k, bytes)
                    both(read.k) { it.readback.add((System.nanoTime() - read.issued) / 1e6) }
                    progressed = true
                }

                // 3. Depth maps that are done.
                while (worker != null) {
                    val result = worker.results.poll() ?: break
                    depths[result.k] = result
                    while (depths.size > 8) depths.remove(depths.firstKey())
                    both(result.k) {
                        it.maps++
                        it.convert.add(result.convertMs); it.infer.add(result.inferMs); it.post.add(result.postMs)
                        arrivals[result.k]?.let { at -> it.ready.add((result.published - at) / 1e6) }
                    }
                    // Kept for every frame, the warm-up too: an early map serves a later frame.
                    arrivals[result.k]?.let { at -> total.made.add(result.k to (result.published - at) / 1e6) }
                    progressed = true
                }

                // 4. A frame's display time: draw both eyes.
                val now = System.nanoTime()
                if (now >= due(next)) {
                    if (next == first && wallStart == 0L) {
                        wallStart = now
                        cpuStart = Process.getElapsedCpuTime()
                        replacedStart = worker?.replaced ?: 0
                        spanStart = now
                    }
                    val slot = slots[Math.floorMod(next, slots.size.toLong()).toInt()]
                    if (slot.k == next) {
                        val best = depths.headMap(next + 1).let { if (it.isEmpty()) null else it[it.lastKey()] }
                        if (best != null && best.k != uploaded) {
                            warp.setDepth(AnalysisTrackStream.Depth(worker!!.width, worker.height, 1f / 255f, 0f, best.depth))
                            uploaded = best.k
                        }
                        if (windowGone() && egl.hasWindow) { egl.dropWindow(); makeOffscreen(); surfaceLost = true }
                        timers.begin(if (measured(next)) listOf(total.warp, span.warp) else emptyList())
                        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, offscreen)
                        GLES30.glClearColor(0f, 0f, 0f, 1f)
                        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
                        warp.drawEye(slot.texture, true, 0, 0, eyeW, eyeH)
                        warp.drawEye(slot.texture, false, eyeW, 0, eyeW, eyeH)
                        timers.end()
                        if (!dumpedEyes && next >= first + cfg.fps && best != null) {
                            val pixels = ByteBuffer.allocateDirect(eyeW * 2 * eyeH * 4).order(ByteOrder.nativeOrder())
                            GLES30.glReadPixels(0, 0, eyeW * 2, eyeH, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
                            val eyes = ByteArray(pixels.capacity()).also { pixels.get(it) }
                            File(dumpDir, "eyes_${eyeW * 2}x$eyeH.rgba").writeBytes(eyes)
                            val map = ByteArray(worker!!.width * worker.height).also { best.depth.duplicate().get(it) }
                            File(dumpDir, "depth_${worker.width}x${worker.height}.gray").writeBytes(map)
                            dumpedEyes = true
                        }
                        draws.add(Pending(Gl.fence(), next, 0, now))
                        if (egl.hasWindow) egl.swap() else GLES30.glFlush()
                        val age = if (uploaded in 0..next) next - uploaded else -1L
                        val own = worker != null && next % cfg.every == 0L
                        both(next) {
                            it.shown++
                            if (worker != null) when {
                                age < 0 -> it.noDepth++
                                age == 0L -> it.age0++
                                age == 1L -> it.age1++
                                age == 2L -> it.age2++
                                else -> it.age3++
                            }
                            if (own) { it.own++; if (age == 0L) it.ownCurrent++ }
                        }
                        next++
                        progressed = true
                    } else if (slot.k > next || now - due(next) > period) {
                        both(next) { it.skipped++ }
                        next++
                        progressed = true
                    } else if (lateMarked != next) {
                        lateMarked = next
                        both(next) { it.decodeLate++ }
                    }
                }

                // 5. Finished draws: when were the eyes really ready?
                while (draws.isNotEmpty() && Gl.signaled(draws.first().sync)) {
                    val draw = draws.removeFirst()
                    GLES30.glDeleteSync(draw.sync)
                    val after = (System.nanoTime() - due(draw.k)) / 1e6
                    both(draw.k) { it.done.add(after); if (after > LATE_MS) it.late++ }
                    progressed = true
                }
                timers.collect()

                if (now - lastThermal > 5_000_000_000L) {
                    lastThermal = now
                    note(Device.thermal(context, JSONObject()))
                }
                if (spanRows && spanStart != Long.MIN_VALUE && now - spanStart >= 10_000_000_000L) {
                    val row = describe(JSONObject().put("kind", "chain_window").put("t_s", ((now - wallStart) / 1e9).toInt()))
                    span.put(row, (now - spanStart) / 1e9)
                    Device.thermal(context, row)
                    note(row)
                    report(row)
                    span = Tally()
                    spanStart = now
                }
                decoder.failure?.let { error("decoder: $it") }

                if (!progressed) {
                    // Sleep until the next display time, or 1 ms when a fence is being polled; a new
                    // frame or depth map wakes it early.
                    val wake = if (reads.isNotEmpty() || draws.isNotEmpty()) now + 1_000_000 else due(next)
                    synchronized(lock) {
                        if (available.get() == 0 && worker?.results?.isEmpty() != false) {
                            lock.wait(((wake - System.nanoTime()) / 1_000_000).coerceAtLeast(1))
                        }
                    }
                }
            }
        } finally {
            decoder.stop()
        }

        val wall = (System.nanoTime() - wallStart) / 1e9
        val row = describe(JSONObject().put("kind", "chain"))
        total.put(row, cfg.seconds)
        if (worker != null) {
            for (other in listOf(50.0, 75.0, 100.0, 150.0)) {
                row.put("stale_pct_at_${other.toInt()}", staleAt(total.made, first, end, period / 1e6, other))
            }
        }
        row.put("replaced", (worker?.replaced ?: 0) - replacedStart)
            .put("cpu_cores", (Process.getElapsedCpuTime() - cpuStart) / 1000.0 / wall)
            .put("decoder", decoder.name)
            .put("window", windowSize.first > 0)
            .put("window_size", "${windowSize.first}x${windowSize.second}")
            .put("surface_lost", surfaceLost)
            .put("finished", next >= end)
            .put("load_ms", worker?.loadMs ?: 0.0)
        Device.thermal(context, row)
        note(row)
        row.put("peak_headroom", peakHeadroom).put("peak_status", peakStatus)
        report(row)
        val error = GLES30.glGetError()
        if (error != GLES30.GL_NO_ERROR) report(JSONObject().put("kind", "gl_error").put("code", error))
        worker?.stop()
        worker?.failure?.let { error("depth model: $it") }
        input.release()
        surfaceTexture.release()
        frames.quitSafely()
    }
}
