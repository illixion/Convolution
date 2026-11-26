package com.illixion.convolution

import android.content.Context
import android.graphics.Bitmap
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.opengl.GLUtils
import android.util.Log
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

@Composable
internal fun StereoPhoto(photo: Bitmap, depth: ByteArray, onRendered: (Boolean) -> Unit) {
    val rendered = rememberUpdatedState(onRendered)
    AndroidView(
        modifier = Modifier.aspectRatio(photo.width.toFloat() / photo.height),
        factory = { context ->
            GLSurfaceView(context).apply {
                setEGLContextClientVersion(3)
                setEGLConfigChooser(8, 8, 8, 8, 16, 0)
                WindowStereo.apply(this, 1)
                // The packed buffer is twice as wide as one eye. The view itself fits one eye.
                val scale = minOf(1f, 1536f / maxOf(photo.width, photo.height))
                holder.setFixedSize(2 * (photo.width * scale).toInt().coerceAtLeast(1),
                    (photo.height * scale).toInt().coerceAtLeast(1))
                setRenderer(StereoPhotoRenderer(context, photo, depth) { okay -> post { rendered.value(okay) } })
                renderMode = GLSurfaceView.RENDERMODE_WHEN_DIRTY
            }
        },
    )
}

private class StereoPhotoRenderer(
    private val context: Context,
    private val photo: Bitmap,
    private val depth: ByteArray,
    private val onRendered: (Boolean) -> Unit,
) : GLSurfaceView.Renderer {
    private var warp: DepthWarpPass? = null
    private var texture = 0
    private var width = 0
    private var height = 0
    private var reported = false

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        // GLSurfaceView owns the EGL context. Handles from a lost context are invalid.
        warp = null
        reported = false
        try {
            GLES30.glClearColor(0f, 0f, 0f, 1f)
            val names = IntArray(1)
            GLES30.glGenTextures(1, names, 0)
            texture = names[0]
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
            GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, photo, 0)
            val pass = DepthWarpPass(context)
            pass.setDepth(PhotoDepth.uploadDepth(depth))
            warp = pass
        } catch (error: RuntimeException) {
            report(false)
        }
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        this.width = width
        this.height = height
    }

    override fun onDrawFrame(gl: GL10?) {
        val pass = warp ?: return
        if (width < 2 || height < 1) return
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
        val half = width / 2
        pass.drawEye(texture, left = true, 0, 0, half, height, frameTopDown = true)
        pass.drawEye(texture, left = false, half, 0, width - half, height, frameTopDown = true)
        if (!reported) report(GLES30.glGetError() == GLES30.GL_NO_ERROR)
    }

    private fun report(okay: Boolean) {
        reported = true
        Log.i("ConvolutionPhotoDepth", "stereo_frame_ready=$okay")
        onRendered(okay)
    }
}
