package com.illixion.convolution.spike

import android.opengl.EGL14
import android.opengl.EGLExt
import android.opengl.GLES31
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * GPU work standing in for AI 3D: a compute pass 24 times a second, sized to
 * take [targetMs] of GPU time, on a low-priority context as the depth model
 * runs (docs/plans/quest-ai-3d.md).
 */
class GpuLoad(private val targetMs: Float) {
    @Volatile private var running = true
    /** GPU wall time and passes per second actually achieved. */
    @Volatile var lastMs = 0f
        private set
    @Volatile var passesPerSecond = 0f
        private set

    private val thread = Thread(::run, "objaudio-gpu-load").apply { start() }

    fun stop() { running = false; thread.join(2000) }

    private fun run() {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        EGL14.eglInitialize(display, IntArray(2), 0, IntArray(2), 1)
        val configs = arrayOfNulls<android.opengl.EGLConfig>(1)
        EGL14.eglChooseConfig(display, intArrayOf(EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT, EGL14.EGL_NONE), 0, configs, 0, 1, IntArray(1), 0)
        // EGL_IMG_context_priority: PRIORITY_LEVEL = LOW.
        val context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, 0x3100, 0x3103, EGL14.EGL_NONE), 0)
        val surface = EGL14.eglCreatePbufferSurface(display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        EGL14.eglMakeCurrent(display, surface, surface, context)
        try { load() } finally {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(display, surface)
            EGL14.eglDestroyContext(display, context)
        }
    }

    private fun load() {
        val shader = GLES31.glCreateShader(GLES31.GL_COMPUTE_SHADER)
        GLES31.glShaderSource(shader, """#version 310 es
            layout(local_size_x = 64) in;
            layout(std430, binding = 0) buffer Data { float v[]; };
            void main() {
                uint i = gl_GlobalInvocationID.x % 16384u;
                float x = v[i];
                for (int k = 0; k < 512; k++) x = fract(x * 1.0001 + 0.1234);
                v[i] = x;
            }""")
        GLES31.glCompileShader(shader)
        val program = GLES31.glCreateProgram()
        GLES31.glAttachShader(program, shader)
        GLES31.glLinkProgram(program)
        val status = IntArray(1)
        GLES31.glGetProgramiv(program, GLES31.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) { Log.e("ConvolutionObjAudio", "gpu_load_failed"); return }
        val buffer = IntArray(1)
        GLES31.glGenBuffers(1, buffer, 0)
        GLES31.glBindBufferBase(GLES31.GL_SHADER_STORAGE_BUFFER, 0, buffer[0])
        GLES31.glBufferData(GLES31.GL_SHADER_STORAGE_BUFFER, 16384 * 4,
            ByteBuffer.allocateDirect(16384 * 4).order(ByteOrder.nativeOrder()), GLES31.GL_DYNAMIC_COPY)
        GLES31.glUseProgram(program)
        var groups = 256f
        val periodNs = 1_000_000_000L / 24
        var passes = 0
        var since = System.nanoTime()
        while (running) {
            val started = System.nanoTime()
            // In eight parts, so the compositor can get in between.
            repeat(8) {
                GLES31.glDispatchCompute(maxOf(1, (groups / 8).toInt()), 1, 1)
                GLES31.glMemoryBarrier(GLES31.GL_SHADER_STORAGE_BARRIER_BIT)
                GLES31.glFlush()
            }
            GLES31.glFinish()
            val took = (System.nanoTime() - started) / 1e6f
            lastMs = took
            groups = (groups * (1 + 0.2f * ((targetMs - took) / maxOf(took, targetMs)))).coerceIn(8f, 400_000f)
            passes++
            val now = System.nanoTime()
            if (now - since >= 5_000_000_000L) { passesPerSecond = passes * 1e9f / (now - since); passes = 0; since = now }
            val rest = periodNs - (now - started)
            if (rest > 0) Thread.sleep(rest / 1_000_000, (rest % 1_000_000).toInt())
        }
    }
}
