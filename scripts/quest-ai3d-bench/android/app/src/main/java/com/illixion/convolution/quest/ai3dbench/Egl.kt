package com.illixion.convolution.quest.ai3dbench

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.view.Surface

/** An ES 3 context with a window surface (RGBA8, 16-bit depth) when there is one, else a pbuffer. */
class Egl(window: Surface?) : AutoCloseable {
    private val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
    private val config: EGLConfig
    private val context: android.opengl.EGLContext
    private val pbuffer: EGLSurface
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE

    init {
        check(EGL14.eglInitialize(display, IntArray(2), 0, IntArray(2), 1)) { "eglInitialize" }
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        EGL14.eglChooseConfig(display, intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, 0x40 /* ES3 */, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_DEPTH_SIZE, 16, EGL14.EGL_NONE,
        ), 0, configs, 0, 1, count, 0)
        config = configs[0] ?: error("no EGL config")
        context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0)
        pbuffer = EGL14.eglCreatePbufferSurface(display, config,
            intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        check(EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)) { "eglMakeCurrent" }
        if (window != null) {
            val surface = EGL14.eglCreateWindowSurface(display, config, window, intArrayOf(EGL14.EGL_NONE), 0)
            if (surface != EGL14.EGL_NO_SURFACE && EGL14.eglMakeCurrent(display, surface, surface, context)) {
                this.window = surface
                EGL14.eglSwapInterval(display, 0)   // never block on the compositor's refresh
            }
        }
    }

    val hasWindow: Boolean get() = window != EGL14.EGL_NO_SURFACE

    fun windowSize(): Pair<Int, Int> {
        val value = IntArray(1)
        EGL14.eglQuerySurface(display, window, EGL14.EGL_WIDTH, value, 0); val width = value[0]
        EGL14.eglQuerySurface(display, window, EGL14.EGL_HEIGHT, value, 0)
        return width to value[0]
    }

    fun swap(): Boolean = EGL14.eglSwapBuffers(display, window)

    /** The window went away (the activity stopped): carry on into an offscreen target. */
    fun dropWindow() {
        if (!hasWindow) return
        EGL14.eglMakeCurrent(display, pbuffer, pbuffer, context)
        EGL14.eglDestroySurface(display, window)
        window = EGL14.EGL_NO_SURFACE
    }

    override fun close() {
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        if (hasWindow) EGL14.eglDestroySurface(display, window)
        EGL14.eglDestroySurface(display, pbuffer)
        EGL14.eglDestroyContext(display, context)
    }
}
