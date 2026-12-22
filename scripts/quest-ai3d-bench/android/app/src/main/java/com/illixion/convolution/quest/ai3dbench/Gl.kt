package com.illixion.convolution.quest.ai3dbench

import android.content.Context
import android.opengl.GLES11Ext
import android.opengl.GLES30
import com.illixion.convolution.SmoothMotionRenderer
import java.nio.ByteBuffer

object Gl {
    const val TIME_ELAPSED = 0x88BF
    const val GPU_DISJOINT = 0x8FBB

    fun name(): Int = IntArray(1).also { GLES30.glGenTextures(1, it, 0) }[0]

    fun texture(width: Int, height: Int, internal: Int = GLES30.GL_RGBA8, format: Int = GLES30.GL_RGBA, type: Int = GLES30.GL_UNSIGNED_BYTE): Int {
        val id = name()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, internal, width, height, 0, format, type, null as ByteBuffer?)
        filters(GLES30.GL_TEXTURE_2D)
        return id
    }

    fun oesTexture(): Int {
        val id = name()
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, id)
        filters(GLES11Ext.GL_TEXTURE_EXTERNAL_OES)
        return id
    }

    private fun filters(target: Int) {
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(target, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
    }

    /** A framebuffer on [texture], with a 16-bit depth buffer when [depth] is given its size. */
    fun framebuffer(texture: Int, depth: Pair<Int, Int>? = null): Int {
        val names = IntArray(1)
        GLES30.glGenFramebuffers(1, names, 0)
        val id = names[0]
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, id)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0)
        if (depth != null) {
            GLES30.glGenRenderbuffers(1, names, 0)
            GLES30.glBindRenderbuffer(GLES30.GL_RENDERBUFFER, names[0])
            GLES30.glRenderbufferStorage(GLES30.GL_RENDERBUFFER, GLES30.GL_DEPTH_COMPONENT16, depth.first, depth.second)
            GLES30.glFramebufferRenderbuffer(GLES30.GL_FRAMEBUFFER, GLES30.GL_DEPTH_ATTACHMENT, GLES30.GL_RENDERBUFFER, names[0])
        }
        check(GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER) == GLES30.GL_FRAMEBUFFER_COMPLETE) { "incomplete framebuffer" }
        return id
    }

    fun program(context: Context, vertex: String, fragment: String): Int =
        SmoothMotionRenderer.buildProgram(context, vertex, fragment) ?: error("$fragment didn't build")

    fun signaled(sync: Long): Boolean {
        val result = GLES30.glClientWaitSync(sync, 0, 0)
        return result == GLES30.GL_ALREADY_SIGNALED || result == GLES30.GL_CONDITION_SATISFIED
    }

    fun fence(): Long = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)

    fun extensions(): String = GLES30.glGetString(GLES30.GL_EXTENSIONS) ?: ""
}

/** GPU time of a stretch of commands (GL_EXT_disjoint_timer_query); one stretch at a time. */
class GpuTimer(private val enabled: Boolean) {
    private val queries = IntArray(64)
    private val free = ArrayDeque<Int>()
    private val pending = ArrayDeque<Pair<Int, List<Stats>>>()
    private var open = false

    init {
        if (enabled) { GLES30.glGenQueries(queries.size, queries, 0); free.addAll(queries.toList()) }
    }

    /** Times the commands until [end], adding the result to each of [into] (none: not timed). */
    fun begin(into: List<Stats>) {
        if (!enabled || open || into.isEmpty()) return
        val id = free.removeFirstOrNull() ?: return
        GLES30.glBeginQuery(Gl.TIME_ELAPSED, id)
        pending.add(id to into)
        open = true
    }

    fun end() {
        if (!open) return
        GLES30.glEndQuery(Gl.TIME_ELAPSED)
        open = false
    }

    fun collect() {
        val value = IntArray(1)
        while (pending.isNotEmpty()) {
            val (id, into) = pending.first()
            if (open && pending.size == 1) return
            GLES30.glGetQueryObjectuiv(id, GLES30.GL_QUERY_RESULT_AVAILABLE, value, 0)
            if (value[0] == 0) return
            GLES30.glGetQueryObjectuiv(id, GLES30.GL_QUERY_RESULT, value, 0)
            pending.removeFirst()
            free.add(id)
            val disjoint = IntArray(1)
            GLES30.glGetIntegerv(Gl.GPU_DISJOINT, disjoint, 0)
            if (disjoint[0] == 0) for (stats in into) stats.add((value[0].toLong() and 0xffffffffL) / 1e6)
        }
    }
}
