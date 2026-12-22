package com.illixion.convolution.ui.viewer

import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.PhotoDepthMap
import com.illixion.convolution.PhotoDepthUnavailable
import com.illixion.convolution.R
import com.illixion.convolution.data.AI3DState
import com.illixion.convolution.StereoPhoto
import com.illixion.convolution.ui.components.BitmapLoad
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.rememberSignedBitmap
import com.illixion.convolution.ui.contracts.Ai3dSource
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dStep
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.ai3dUi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/**
 * One picture filling its space: 2D with zoom, or AI 3D once its depth is
 * ready. [onSettled] runs when what will be shown is shown, which is when a
 * slideshow starts counting. [onAi3d] follows the 3D conversion.
 */
@Composable
fun ViewerImage(
    server: SignedServer?,
    url: String,
    title: String,
    modifier: Modifier = Modifier,
    adjustment: ColorFilter? = null,
    stereo: Boolean = false,
    onSettled: () -> Unit = {},
    onAi3d: (Ai3dState) -> Unit = {},
) {
    val context = LocalContext.current
    val load = rememberSignedBitmap(server, url, 2048)
    val image = (load as? BitmapLoad.Loaded)?.bitmap
    val settled by rememberUpdatedState(onSettled)
    val report by rememberUpdatedState(onAi3d)
    var scale by remember(url) { mutableFloatStateOf(1f) }
    var offset by remember(url) { mutableStateOf(Offset.Zero) }
    var depth by remember(image, stereo) { mutableStateOf<PhotoDepthMap?>(null) }
    var depthFailed by remember(image, stereo) { mutableStateOf(false) }
    var stereoReady by remember(image, stereo) { mutableStateOf(false) }
    var stereoSurfaceUsed by remember(image) { mutableStateOf(false) }

    LaunchedEffect(image, stereo, load) {
        if (load == BitmapLoad.Loading) return@LaunchedEffect
        if (stereo && image != null) {
            stereoSurfaceUsed = true
            report(Ai3dState.Preparing(if (PhotoDepth.installed(context)) Ai3dStep.EstimatingDepth
                else Ai3dStep.DownloadingModel))
            try {
                depth = PhotoDepth.estimate(context.applicationContext, image) { report(ai3dUi(it, true).state) }
                return@LaunchedEffect // The first stereo frame starts the slideshow timer.
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (unavailable: PhotoDepthUnavailable) {
                depthFailed = true
                report(ai3dUi(AI3DState.Unavailable(unavailable.reason), true).state)
            } catch (_: Exception) {
                depthFailed = true
                report(Ai3dState.Unavailable(Ai3dReason.Failed))
            }
        }
        settled()
    }
    LaunchedEffect(depth, stereoReady, depthFailed) {
        if (depth != null && !stereoReady && !depthFailed) {
            delay(5000)
            depthFailed = true
            report(Ai3dState.Unavailable(Ai3dReason.Failed))
            settled()
        }
    }

    var frame = modifier
    if (!stereo) frame = frame.pointerInput(url) {
        detectTransformGestures { _, pan, zoom, _ ->
            scale = (scale * zoom).coerceIn(1f, 4f)
            val maxX = size.width * (scale - 1f) / 2
            val maxY = size.height * (scale - 1f) / 2
            offset = Offset((offset.x + pan.x).coerceIn(-maxX, maxX), (offset.y + pan.y).coerceIn(-maxY, maxY))
        }
    }
    Box(frame.clipToBounds(), contentAlignment = Alignment.Center) {
        if (image != null && stereoSurfaceUsed) {
            StereoPhoto(image, if (depthFailed) null else depth, visible = stereoReady && !depthFailed) { okay ->
                stereoReady = okay
                depthFailed = !okay
                report(if (okay) Ai3dState.Ready(Ai3dSource.OnDevice) else Ai3dState.Unavailable(Ai3dReason.Failed))
                settled()
            }
        }
        when {
            stereoReady && !depthFailed -> Unit
            image != null -> Image(image.asImageBitmap(),
                contentDescription = title.ifBlank { stringResource(R.string.viewer_picture) },
                modifier = Modifier.fillMaxSize().graphicsLayer {
                    clip = true
                    scaleX = scale
                    scaleY = scale
                    translationX = offset.x
                    translationY = offset.y
                }, contentScale = ContentScale.Fit, colorFilter = adjustment)
            load == BitmapLoad.Loading -> Spinner()
            else -> Text(stringResource(R.string.viewer_load_failed))
        }
        if (stereo && image != null && (depth == null || depthFailed)) {
            val message = when {
                depthFailed -> stringResource(R.string.viewer_3d_unavailable)
                !PhotoDepth.installed(context) -> stringResource(R.string.viewer_preparing_model)
                else -> stringResource(R.string.viewer_preparing_3d)
            }
            Surface(Modifier.align(Alignment.TopCenter).padding(top = 72.dp), shape = RoundedCornerShape(12.dp),
                colors = panelColors()) {
                Text(message, Modifier.padding(horizontal = 14.dp, vertical = 8.dp))
            }
        }
    }
}

/** The adjustments of the Vision Pro's viewer, as one colour matrix. */
fun photoColorFilter(brightness: Float, contrast: Float, saturation: Float): ColorFilter? {
    if (brightness == 0f && contrast == 1f && saturation == 1f) return null
    val offset = (brightness + (1f - contrast) / 2f) * 255f
    val matrix = ColorMatrix().apply {
        setToSaturation(saturation)
        for (row in 0..2) {
            for (column in 0..2) this[row, column] *= contrast
            this[row, 4] = offset
        }
    }
    return ColorFilter.colorMatrix(matrix)
}
