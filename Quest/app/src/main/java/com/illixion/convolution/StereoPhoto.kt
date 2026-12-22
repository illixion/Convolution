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
import com.illixion.convolution.ui.components.WindowStereo
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10

@Composable
internal fun StereoPhoto(photo: Bitmap, depth: PhotoDepthMap?, visible: Boolean, onRendered: (Boolean) -> Unit,
                         maxEyeSide: Int = 1536) {
    val rendered = rememberUpdatedState(onRendered)
    AndroidView(
        modifier = Modifier.aspectRatio(photo.width.toFloat() / photo.height),
        factory = { context -> StereoPhotoView(context, photo, maxEyeSide) { okay -> rendered.value(okay) } },
        update = { view -> view.showDepth(depth, visible) },
    )
}

/** Retains the compositor surface across 2D/3D switches for the same photo. */
private class StereoPhotoView(context: Context, photo: Bitmap, maxEyeSide: Int, report: (Boolean) -> Unit) :
    GLSurfaceView(context) {
    private var lastDepth: PhotoDepthMap? = null
    private val renderer = StereoPhotoRenderer(context, photo) { depth, okay ->
        post { if (lastDepth === depth) report(okay) }
    }

    init {
        alpha = 0f
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 8, 16, 0)
        WindowStereo.apply(this, 1)
        val scale = minOf(1f, maxEyeSide.toFloat() / maxOf(photo.width, photo.height))
        holder.setFixedSize(2 * (photo.width * scale).toInt().coerceAtLeast(1),
            (photo.height * scale).toInt().coerceAtLeast(1))
        setRenderer(renderer)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    fun showDepth(depth: PhotoDepthMap?, visible: Boolean) {
        alpha = if (visible) 1f else 0f
        if (lastDepth === depth) return
        lastDepth = depth
        queueEvent { renderer.setDepth(depth) }
        if (depth != null) requestRender()
    }
}

private class StereoPhotoRenderer(
    private val context: Context,
    private val photo: Bitmap,
    private val onRendered: (PhotoDepthMap, Boolean) -> Unit,
) : GLSurfaceView.Renderer {
    private var warp: DepthWarpPass? = null
    private var texture = 0
    private var width = 0
    private var height = 0
    private var depth: PhotoDepthMap? = null
    private var uploaded = false

    fun setDepth(depth: PhotoDepthMap?) {
        this.depth = depth
        uploaded = false
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        warp = null
        texture = 0
        uploaded = false
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        this.width = width
        this.height = height
    }

    override fun onDrawFrame(gl: GL10?) {
        val currentDepth = depth ?: return
        if (width < 2 || height < 1) return
        try {
            val pass = warp ?: setup()
            if (!uploaded) pass.setDepth(PhotoDepth.uploadDepth(currentDepth))
            GLES30.glClearColor(0f, 0f, 0f, 1f)
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT or GLES30.GL_DEPTH_BUFFER_BIT)
            val half = width / 2
            pass.drawEye(texture, left = true, 0, 0, half, height, frameTopDown = true)
            pass.drawEye(texture, left = false, half, 0, width - half, height, frameTopDown = true)
            if (!uploaded) {
                val okay = GLES30.glGetError() == GLES30.GL_NO_ERROR
                uploaded = okay
                report(currentDepth, okay)
            }
        } catch (error: RuntimeException) {
            report(currentDepth, false)
        }
    }

    private fun setup(): DepthWarpPass {
        val names = IntArray(1)
        GLES30.glGenTextures(1, names, 0)
        texture = names[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, photo, 0)
        return DepthWarpPass(context).also { warp = it }
    }

    private fun report(depth: PhotoDepthMap, okay: Boolean) {
        Log.i("ConvolutionPhotoDepth", "stereo_frame_ready=$okay")
        onRendered(depth, okay)
    }
}
