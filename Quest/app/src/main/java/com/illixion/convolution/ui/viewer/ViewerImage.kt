package com.illixion.convolution.ui.viewer

import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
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
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.PhotoDepthMap
import com.illixion.convolution.PhotoDepthUnavailable
import com.illixion.convolution.R
import com.illixion.convolution.StereoPhoto
import com.illixion.convolution.data.AI3DState
import com.illixion.convolution.quest.depth.DepthSelection
import com.illixion.convolution.ui.components.SignedImages
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dSource
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dStep
import com.illixion.convolution.ui.contracts.ai3dUi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

/** One picture the viewer shows; a null [bitmap] could not be loaded. */
data class Slide(val id: String, val title: String, val bitmap: Bitmap?)

/** The last few decoded pictures, so the next one is there when it is wanted. */
class BitmapShelf(private val capacity: Int = 3) {
    private val held = LinkedHashMap<String, Bitmap>(capacity, 0.75f, true)

    /** Null when the server or the picture can't give one. */
    suspend fun load(server: SignedServer, url: String): Bitmap? {
        held[url]?.let { return it }
        val bitmap = try {
            withContext(Dispatchers.IO) { SignedImages.read(server, url, VIEWER_MAX_SIDE) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        } catch (_: OutOfMemoryError) {
            null
        } ?: return null
        held[url] = bitmap
        while (held.size > capacity) held.remove(held.keys.first())
        return bitmap
    }
}

/** How far the flat picture is zoomed and moved. */
class ZoomState {
    var scale by mutableFloatStateOf(1f)
        private set
    var offset by mutableStateOf(Offset.Zero)
        private set

    fun change(zoom: Float, pan: Offset, size: IntSize) {
        scale = (scale * zoom).coerceIn(1f, 4f)
        val maxX = size.width * (scale - 1f) / 2
        val maxY = size.height * (scale - 1f) / 2
        offset = Offset((offset.x + pan.x).coerceIn(-maxX, maxX), (offset.y + pan.y).coerceIn(-maxY, maxY))
    }

    fun reset() {
        scale = 1f
        offset = Offset.Zero
    }
}

/**
 * A tap, a pinch, a pan of a zoomed picture, a sideways swipe to the next one,
 * and the thumbstick's sideways scroll.
 */
@Composable
fun Modifier.pictureGestures(zoom: ZoomState, zoomable: Boolean, onTap: () -> Unit, onStep: (Int) -> Unit): Modifier {
    val tap by rememberUpdatedState(onTap)
    val step by rememberUpdatedState(onStep)
    return pointerInput(zoom, zoomable) {
        val swipe = 72.dp.toPx()
        awaitEachGesture {
            awaitFirstDown()
            var total = Offset.Zero
            var moved = false
            var pinched = false
            while (true) {
                val event = awaitPointerEvent()
                val pressed = event.changes.filter { it.pressed }
                if (pressed.isEmpty()) break
                if (pressed.size > 1) {
                    pinched = true
                    if (zoomable) zoom.change(event.calculateZoom(), event.calculatePan(), size)
                    event.changes.forEach { it.consume() }
                } else {
                    val delta = pressed[0].positionChange()
                    total += delta
                    if (total.getDistance() > viewConfiguration.touchSlop) moved = true
                    if (moved && zoomable && zoom.scale > 1f) {
                        zoom.change(1f, delta, size)
                        pressed[0].consume()
                    }
                }
            }
            if (!moved && !pinched) tap()
            else if (!pinched && zoom.scale <= 1f) swipeStep(total.x, total.y, swipe).let { if (it != 0) step(it) }
        }
    }.pointerInput(Unit) {
        val scrolls = ScrollSteps()
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent()
                if (event.type != PointerEventType.Scroll) continue
                val delta = event.changes.fold(0f) { sum, change -> sum + change.scrollDelta.x }
                if (delta == 0f) continue
                event.changes.forEach { it.consume() }
                scrolls.add(delta, SystemClock.uptimeMillis()).let { if (it != 0) step(it) }
            }
        }
    }
}

/**
 * The picture filling the window. 3D is drawn by the compositor behind the
 * window; the flat picture covers it until the first stereo frame is there,
 * and then fades away. [onConversion] follows each picture's 3D.
 */
@Composable
fun PictureStage(
    slide: Slide?,
    wanted: Boolean,
    attempt: Int,
    adjustment: ColorFilter?,
    zoom: ZoomState,
    crossfadeMillis: Int,
    onConversion: (String, Ai3dState, DepthSelection.Processor?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    Box(modifier.clipToBounds(), contentAlignment = Alignment.Center) {
        val bitmap = slide?.bitmap
        val stereo = if (slide != null && bitmap != null) key(bitmap) {
            stereoLayer(slide.id, bitmap, wanted, attempt, lifecycle.isAtLeast(Lifecycle.State.RESUMED),
                onConversion)
        } else false

        val fade = remember { Animatable(1f) }
        LaunchedEffect(stereo) { if (stereo) fade.animateTo(0f, tween(250)) else fade.snapTo(1f) }
        // A new picture is flat at once, not after the fade has been undone.
        val flat = if (stereo) fade.value else 1f
        Crossfade(targetState = slide, modifier = Modifier.fillMaxSize().graphicsLayer { alpha = flat },
            animationSpec = tween(crossfadeMillis), label = "picture") { shown ->
            val image = shown?.bitmap
            if (image != null && flat > 0f) {
                Image(image.asImageBitmap(),
                    contentDescription = shown.title.ifBlank { stringResource(R.string.viewer_picture) },
                    modifier = Modifier.fillMaxSize().graphicsLayer {
                        clip = true
                        scaleX = zoom.scale
                        scaleY = zoom.scale
                        translationX = zoom.offset.x
                        translationY = zoom.offset.y
                    }, contentScale = ContentScale.Fit, colorFilter = adjustment)
            } else Box(Modifier.fillMaxSize())
        }
    }
}

private const val STEREO_TIMEOUT_MILLIS = 5_000L

/** The depth and the stereo surface of one picture. True while its 3D frame is the picture shown. */
@Composable
private fun stereoLayer(
    id: String,
    bitmap: Bitmap,
    wanted: Boolean,
    attempt: Int,
    resumed: Boolean,
    onConversion: (String, Ai3dState, DepthSelection.Processor?) -> Unit,
): Boolean {
    val context = LocalContext.current.applicationContext
    val report by rememberUpdatedState(onConversion)
    var depth by remember(wanted, attempt) { mutableStateOf<PhotoDepthMap?>(null) }
    var failed by remember(wanted, attempt) { mutableStateOf(false) }
    var rendered by remember(wanted, attempt) { mutableStateOf(false) }
    // The compositor surface stays through 2D and back once a picture has had it.
    var used by remember { mutableStateOf(false) }

    LaunchedEffect(wanted, attempt) {
        if (!wanted) return@LaunchedEffect
        used = true
        report(id, Ai3dState.Preparing(if (PhotoDepth.installed(context)) Ai3dStep.EstimatingDepth
            else Ai3dStep.DownloadingModel), null)
        try {
            depth = PhotoDepth.estimate(context, bitmap) { report(id, ai3dUi(it, true).state, null) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (unavailable: PhotoDepthUnavailable) {
            failed = true
            report(id, ai3dUi(AI3DState.Unavailable(unavailable.reason), true).state, null)
        } catch (_: Exception) {
            failed = true
            report(id, Ai3dState.Unavailable(Ai3dReason.Failed), null)
        }
    }
    // A surface that never draws is a failure, not a wait. It only counts while the window can draw.
    LaunchedEffect(depth, rendered, failed, resumed) {
        if (resumed && depth != null && !rendered && !failed) {
            delay(STEREO_TIMEOUT_MILLIS)
            failed = true
            report(id, Ai3dState.Unavailable(Ai3dReason.Failed), null)
        }
    }
    if (used) {
        StereoPhoto(bitmap, if (failed) null else depth, visible = wanted && rendered && !failed, onRendered = { okay ->
            rendered = okay
            failed = !okay
            report(id, if (okay) Ai3dState.Ready(Ai3dSource.OnDevice) else Ai3dState.Unavailable(Ai3dReason.Failed),
                depth?.processor)
        }, maxEyeSide = STEREO_EYE_SIDE)
    }
    return wanted && rendered && !failed
}

/** Each eye's longest side: what the flat picture shows in a large window. */
private const val STEREO_EYE_SIDE = 2048

/** The adjustments of the Vision Pro's viewer, as one colour matrix. */
fun photoColorFilter(adjustments: Adjustments): ColorFilter? {
    if (adjustments.isDefault) return null
    val (brightness, contrast, saturation) = adjustments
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
