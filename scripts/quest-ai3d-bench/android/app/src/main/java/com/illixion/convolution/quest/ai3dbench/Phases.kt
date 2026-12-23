package com.illixion.convolution.quest.ai3dbench

import android.content.Context
import android.graphics.SurfaceTexture
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.sqrt

/** The stages on their own: decode to texture flat out, and inference per input size. */
object Phases {
    /** As many frames as the decoder can put into a texture (and copy to RGBA), unpaced. */
    fun decode(context: Context, cfg: Config, clips: File, report: (JSONObject) -> Unit) {
        Egl(null).use {
            val oes = Gl.oesTexture()
            val frames = HandlerThread("frames").apply { start() }
            val surfaceTexture = SurfaceTexture(oes)
            surfaceTexture.setDefaultBufferSize(cfg.width, cfg.height)
            val available = AtomicInteger()
            val lock = Object()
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
            val framebuffer = Gl.framebuffer(Gl.texture(cfg.width, cfg.height))
            val timers = GpuTimer(Gl.extensions().contains("GL_EXT_disjoint_timer_query"))
            val gpu = Stats()
            val permits = Semaphore(3)
            val decoder = Decoder(File(clips, cfg.clip), cfg.fps, input) { _, render ->
                permits.acquire()
                render(System.nanoTime())
            }
            val matrix = FloatArray(16)
            decoder.start()
            val start = System.nanoTime()
            var counted = 0
            var countFrom = 0L
            var last = 0L
            try {
                while (true) {
                    val now = System.nanoTime()
                    if (countFrom != 0L && now - countFrom >= cfg.seconds * 1e9) break
                    if (countFrom == 0L && now - start >= cfg.warmup * 1e9) countFrom = now
                    if (now - start > (cfg.warmup + cfg.seconds + 10) * 1e9) break
                    decoder.failure?.let { error("decoder: $it") }
                    if (available.get() == 0) {
                        synchronized(lock) { if (available.get() == 0) lock.wait(5) }
                        continue
                    }
                    available.decrementAndGet()
                    surfaceTexture.updateTexImage()
                    surfaceTexture.getTransformMatrix(matrix)
                    timers.begin(if (countFrom != 0L) listOf(gpu) else emptyList())
                    GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
                    GLES30.glViewport(0, 0, cfg.width, cfg.height)
                    GLES30.glUseProgram(copy)
                    GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
                    GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oes)
                    GLES30.glUniform1i(copyFrame, 0)
                    GLES30.glUniformMatrix4fv(copyTransform, 1, false, matrix, 0)
                    GLES30.glBindVertexArray(triangle)
                    GLES30.glDrawArrays(GLES30.GL_TRIANGLES, 0, 3)
                    timers.end()
                    val fence = Gl.fence()
                    GLES30.glClientWaitSync(fence, GLES30.GL_SYNC_FLUSH_COMMANDS_BIT, 1_000_000_000L)
                    GLES30.glDeleteSync(fence)
                    timers.collect()
                    permits.release()
                    if (countFrom != 0L) { counted++; last = System.nanoTime() }
                }
            } finally {
                decoder.stop()
            }
            val row = JSONObject().put("kind", "decode").put("res", cfg.res).put("clip_fps", cfg.fps)
                .put("frames", counted).put("max_fps", if (last > countFrom) counted / ((last - countFrom) / 1e9) else 0.0)
                .put("decoder", decoder.name)
            gpu.put(row, "copy_gpu_ms")
            report(Device.thermal(context, row))
            input.release()
            surfaceTexture.release()
            frames.quitSafely()
        }
    }

    /** Model load and run times per input size, and how close the GPU's map is to PyTorch's. */
    fun infer(context: Context, data: File, sizes: List<String>, priority: String, report: (JSONObject) -> Unit) {
        for (size in sizes) {
            val row = JSONObject().put("kind", "infer").put("depth", size).put("priority", priority)
            try {
                val file = File(data, "dav2s_$size.tflite")
                var started = System.nanoTime()
                Model(file, File(context.cacheDir, "gpu-programs"), "infer-$size-$priority", "gpu", priority).use { model ->
                    row.put("create_ms", (System.nanoTime() - started) / 1e6)
                    row.put("fully_accelerated", model.compiled.isFullyAccelerated())
                    val pixels = floats(File(data, "$size.in.f32"))
                    started = System.nanoTime()
                    var output = model.run(pixels)
                    row.put("first_ms", (System.nanoTime() - started) / 1e6)
                    val times = Stats()
                    repeat(20) {
                        started = System.nanoTime()
                        output = model.run(pixels)
                        times.add((System.nanoTime() - started) / 1e6)
                    }
                    times.put(row, "run_ms")
                    compare(output, floats(File(data, "$size.ref.f32")), row)
                }
            } catch (error: Throwable) {
                row.put("error", error.javaClass.simpleName + ": " + error.message?.take(300))
            }
            report(Device.thermal(context, row))
        }
    }

    private fun floats(file: File): FloatArray {
        val bytes = file.readBytes()
        val out = FloatArray(bytes.size / 4)
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(out)
        return out
    }

    /** Pearson correlation and mean error after a least-squares scale and shift, over the reference's range. */
    private fun compare(out: FloatArray, reference: FloatArray, row: JSONObject) {
        var n = 0; var sa = 0.0; var sr = 0.0; var saa = 0.0; var srr = 0.0; var sar = 0.0
        var low = Double.MAX_VALUE; var high = -Double.MAX_VALUE
        for (i in reference.indices) {
            val a = out[i].toDouble(); val r = reference[i].toDouble()
            if (!a.isFinite()) { row.put("nonfinite", true); return }
            n++; sa += a; sr += r; saa += a * a; srr += r * r; sar += a * r
            low = minOf(low, r); high = maxOf(high, r)
        }
        val cov = sar / n - (sa / n) * (sr / n)
        val va = saa / n - (sa / n) * (sa / n); val vr = srr / n - (sr / n) * (sr / n)
        val scale = cov / va; val shift = sr / n - scale * sa / n
        var error = 0.0
        for (i in 0 until n) error += abs(scale * out[i] + shift - reference[i]) / (high - low)
        row.put("corr", cov / sqrt(va * vr)).put("mae_pct", error / n * 100)
    }
}
