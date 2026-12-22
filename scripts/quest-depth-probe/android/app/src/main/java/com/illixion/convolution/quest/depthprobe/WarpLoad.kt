package com.illixion.convolution.quest.depthprobe

import android.content.Context
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.GLES30
import android.os.SystemClock
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The stereo cost beside inference: the app's own depth warp (depth_warp.*, copied
 * from Quest/app at build time) drawn for both eyes, [hz] times a second, into an
 * offscreen target. A video player redraws once per video frame (24 to 60 Hz); 72
 * is the worst case. Reports GPU frame times (with glFinish) and missed slots.
 * Video decode runs on fixed-function hardware and is not modelled here.
 */
class WarpLoad(private val context: Context, private val depth: FloatArray, private val dw: Int, private val dh: Int, private val hz: Double) {
    private val columns = 769; private val rows = 433
    private val eyeWidth = 1440; private val eyeHeight = 810
    private val frameNanos = (1e9 / hz).toLong()
    @Volatile private var running = true
    private val times = ArrayList<Double>()
    private var late = 0
    private var thread: Thread? = null

    fun start() {
        thread = Thread({ loop() }, "warp-load").apply { start() }
    }

    fun stop() { running = false; thread?.join(2000) }

    fun takeStats(row: JSONObject) = synchronized(times) {
        if (times.isNotEmpty()) {
            val sorted = times.sorted()
            row.put("warp_frames", sorted.size).put("warp_p50_ms", sorted[sorted.size / 2])
                .put("warp_p95_ms", sorted[(sorted.size * 95) / 100]).put("warp_late", late)
        }
        times.clear(); late = 0
    }

    private fun shader(type: Int, name: String): Int {
        val id = GLES30.glCreateShader(type)
        GLES30.glShaderSource(id, context.assets.open(name).bufferedReader().readText())
        GLES30.glCompileShader(id)
        val ok = IntArray(1); GLES30.glGetShaderiv(id, GLES30.GL_COMPILE_STATUS, ok, 0)
        check(ok[0] != 0) { GLES30.glGetShaderInfoLog(id) }
        return id
    }

    private fun texture(width: Int, height: Int, internal: Int, format: Int, type: Int, data: ByteBuffer?): Int {
        val id = IntArray(1); GLES30.glGenTextures(1, id, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id[0])
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, internal, width, height, 0, format, type, data)
        for ((p, v) in listOf(GLES30.GL_TEXTURE_MIN_FILTER to GLES30.GL_LINEAR, GLES30.GL_TEXTURE_MAG_FILTER to GLES30.GL_LINEAR,
            GLES30.GL_TEXTURE_WRAP_S to GLES30.GL_CLAMP_TO_EDGE, GLES30.GL_TEXTURE_WRAP_T to GLES30.GL_CLAMP_TO_EDGE))
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, p, v)
        return id[0]
    }

    private fun loop() {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        EGL14.eglInitialize(display, IntArray(2), 0, IntArray(2), 1)
        val configs = arrayOfNulls<EGLConfig>(1); val n = IntArray(1)
        EGL14.eglChooseConfig(display, intArrayOf(EGL14.EGL_RENDERABLE_TYPE, 0x40, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT, EGL14.EGL_NONE), 0, configs, 0, 1, n, 0)
        val egl = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0)
        val surface = EGL14.eglCreatePbufferSurface(display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        EGL14.eglMakeCurrent(display, surface, surface, egl)

        val program = GLES30.glCreateProgram()
        GLES30.glAttachShader(program, shader(GLES30.GL_VERTEX_SHADER, "depth_warp.vert"))
        GLES30.glAttachShader(program, shader(GLES30.GL_FRAGMENT_SHADER, "depth_warp.frag"))
        GLES30.glLinkProgram(program)

        var low = Float.MAX_VALUE; var high = -Float.MAX_VALUE
        for (v in depth) { low = minOf(low, v); high = maxOf(high, v) }
        val bytes = ByteBuffer.allocateDirect(dw * dh)
        for (v in depth) bytes.put(((v - low) / (high - low) * 255).toInt().toByte())
        bytes.rewind()
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
        val depthTexture = texture(dw, dh, GLES30.GL_R8, GLES30.GL_RED, GLES30.GL_UNSIGNED_BYTE, bytes)
        val frame = ByteBuffer.allocateDirect(1920 * 1080 * 4).order(ByteOrder.nativeOrder())
        for (i in 0 until 1920 * 1080) { frame.putInt(-0x1000000 or (i * 31)) }
        frame.rewind()
        val frameTexture = texture(1920, 1080, GLES30.GL_RGBA8, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, frame)

        val color = texture(eyeWidth * 2, eyeHeight, GLES30.GL_RGB10_A2, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_INT_2_10_10_10_REV, null)
        val names = IntArray(1)
        GLES30.glGenRenderbuffers(1, names, 0); val depthBuffer = names[0]
        GLES30.glBindRenderbuffer(GLES30.GL_RENDERBUFFER, depthBuffer)
        GLES30.glRenderbufferStorage(GLES30.GL_RENDERBUFFER, GLES30.GL_DEPTH_COMPONENT16, eyeWidth * 2, eyeHeight)
        GLES30.glGenFramebuffers(1, names, 0)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, names[0])
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, color, 0)
        GLES30.glFramebufferRenderbuffer(GLES30.GL_FRAMEBUFFER, GLES30.GL_DEPTH_ATTACHMENT, GLES30.GL_RENDERBUFFER, depthBuffer)

        val indices = IntArray((columns - 1) * (rows - 1) * 6)
        var k = 0
        for (y in 0 until rows - 1) for (x in 0 until columns - 1) {
            val a = y * columns + x; val b = a + 1; val c = a + columns; val d = c + 1
            indices[k++] = a; indices[k++] = c; indices[k++] = b; indices[k++] = b; indices[k++] = c; indices[k++] = d
        }
        GLES30.glGenVertexArrays(1, names, 0); GLES30.glBindVertexArray(names[0])
        GLES30.glGenBuffers(1, names, 0); GLES30.glBindBuffer(GLES30.GL_ELEMENT_ARRAY_BUFFER, names[0])
        val buffer = ByteBuffer.allocateDirect(indices.size * 4).order(ByteOrder.nativeOrder()).asIntBuffer().put(indices).rewind()
        GLES30.glBufferData(GLES30.GL_ELEMENT_ARRAY_BUFFER, indices.size * 4, buffer, GLES30.GL_STATIC_DRAW)

        GLES30.glUseProgram(program)
        fun at(name: String) = GLES30.glGetUniformLocation(program, name)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0); GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, frameTexture)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1); GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, depthTexture)
        GLES30.glUniform1i(at("frame"), 0); GLES30.glUniform1i(at("depthMap"), 1); GLES30.glUniform1i(at("frameTopDown"), 0)
        GLES30.glUniform2f(at("gridSize"), columns.toFloat(), rows.toFloat())
        GLES30.glUniform1f(at("depthStrength"), 0.008f); GLES30.glUniform1f(at("convergence"), 1f)
        GLES30.glUniform1f(at("depthValueScale"), 1f); GLES30.glUniform1f(at("depthValueBias"), 0f)
        GLES30.glUniform2f(at("depthBudget"), 0.08f, 0.7f); GLES30.glUniform1f(at("edgeFill"), 1f)
        GLES30.glEnable(GLES30.GL_DEPTH_TEST)

        var next = SystemClock.elapsedRealtimeNanos()
        while (running) {
            val wait = next - SystemClock.elapsedRealtimeNanos()
            if (wait > 0) Thread.sleep(wait / 1_000_000, (wait % 1_000_000).toInt())
            val t = SystemClock.elapsedRealtimeNanos()
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
            for (eye in 0..1) {
                GLES30.glViewport(eye * eyeWidth, 0, eyeWidth, eyeHeight)
                GLES30.glUniform1f(at("eyeSign"), if (eye == 0) 1f else -1f)
                GLES30.glDrawElements(GLES30.GL_TRIANGLES, indices.size, GLES30.GL_UNSIGNED_INT, 0)
            }
            GLES30.glFinish()
            val took = SystemClock.elapsedRealtimeNanos() - t
            synchronized(times) { times.add(took / 1e6); if (took > frameNanos) late++ }
            next = maxOf(next + frameNanos, SystemClock.elapsedRealtimeNanos())
        }
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        EGL14.eglDestroySurface(display, surface); EGL14.eglDestroyContext(display, egl)
    }
}
