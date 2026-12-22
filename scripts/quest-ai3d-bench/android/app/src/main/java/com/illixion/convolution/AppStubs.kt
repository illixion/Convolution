package com.illixion.convolution

// The pieces of the Convolution app that DepthWarpPass.kt (copied into the build by run.sh) refers to,
// reduced to what the benchmark needs. buildProgram and meshGridIndices mirror
// SmoothMotionRenderer.buildProgram and AnalysisWindow.kt's meshGridIndices.
import android.content.Context
import android.opengl.GLES30
import android.util.Log
import java.nio.ByteBuffer

class AnalysisTrackStream {
    class Depth(val width: Int, val height: Int, val scale: Float, val offset: Float, val bytes: ByteBuffer)
}

class SmoothMotionRenderer private constructor() {
    companion object {
        fun buildProgram(context: Context, vertex: String, fragment: String): Int? {
            fun shader(type: Int, name: String): Int? {
                val source = context.assets.open("smooth-motion/$name").use { String(it.readBytes(), Charsets.UTF_8) }
                val id = GLES30.glCreateShader(type)
                GLES30.glShaderSource(id, source)
                GLES30.glCompileShader(id)
                val ok = IntArray(1)
                GLES30.glGetShaderiv(id, GLES30.GL_COMPILE_STATUS, ok, 0)
                if (ok[0] == 0) { Log.e("AI3DBench", "shader $name: ${GLES30.glGetShaderInfoLog(id)}"); return null }
                return id
            }
            val v = shader(GLES30.GL_VERTEX_SHADER, vertex) ?: return null
            val f = shader(GLES30.GL_FRAGMENT_SHADER, fragment) ?: return null
            val id = GLES30.glCreateProgram()
            GLES30.glAttachShader(id, v); GLES30.glAttachShader(id, f)
            GLES30.glLinkProgram(id)
            GLES30.glDeleteShader(v); GLES30.glDeleteShader(f)
            val ok = IntArray(1)
            GLES30.glGetProgramiv(id, GLES30.GL_LINK_STATUS, ok, 0)
            return if (ok[0] == 0) null else id
        }
    }
}

internal fun meshGridIndices(columns: Int, rows: Int): IntArray {
    require(columns >= 2 && rows >= 2) { "a grid has cells" }
    val out = IntArray((columns - 1) * (rows - 1) * 6)
    var n = 0
    for (y in 0 until rows - 1) {
        for (x in 0 until columns - 1) {
            val i = y * columns + x
            out[n++] = i; out[n++] = i + columns; out[n++] = i + 1
            out[n++] = i + 1; out[n++] = i + columns; out[n++] = i + columns + 1
        }
    }
    return out
}
