package com.illixion.convolution.ui.viewer

import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dSource
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dStep
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.FormatStyle
import java.util.Locale
import kotlin.math.abs

/** The rules of the viewer and the slideshow, free of Compose and Android. */

/** The model's download, as far as this app knows. */
sealed interface ModelDownload {
    data object Idle : ModelDownload
    /** [fraction] is null before the first byte. */
    data class Running(val fraction: Float?) : ModelDownload
    data class Failed(val reason: AI3DUnavailable) : ModelDownload
}

/**
 * What the 2D | AI 3D control shows. [conversion] is this picture's, once 3D is
 * wanted. The picture is 2D in every state but [Ai3dState.Ready].
 */
fun viewerAi3d(
    supportsStereo: Boolean,
    wanted: Boolean,
    conversion: Ai3dState?,
    installed: Boolean,
    download: ModelDownload,
    modelBytes: Long,
): Ai3dState {
    val running = download as? ModelDownload.Running
    return when {
        !supportsStereo -> Ai3dState.Unavailable(Ai3dReason.HeadsetSoftware)
        wanted -> conversion ?: Ai3dState.Preparing(
            if (installed) Ai3dStep.EstimatingDepth else Ai3dStep.DownloadingModel, running?.fraction)
        running != null -> Ai3dState.Preparing(Ai3dStep.DownloadingModel, running.fraction)
        installed -> Ai3dState.Available
        else -> Ai3dState.NeedsModel(modelBytes)
    }
}

/**
 * Whether a viewer opens in 3D: asked for ("View in AI 3D"), or the default for
 * what it opens as. Never where that would need a question or a download first.
 */
fun startsIn3d(
    supportsStereo: Boolean,
    installed: Boolean,
    asked: Boolean,
    slideshow: Boolean,
    photosDefault: Boolean,
    slideshowDefault: Boolean,
): Boolean = supportsStereo && installed && (asked || if (slideshow) slideshowDefault else photosDefault)

/** The states the debug switch can put on the control, by name. */
fun debugStates(modelBytes: Long): List<Pair<String, Ai3dState?>> = listOf(
    "actual" to null,
    "available" to Ai3dState.Available,
    "needs-model" to Ai3dState.NeedsModel(modelBytes),
    "downloading" to Ai3dState.Preparing(Ai3dStep.DownloadingModel, 0.4f),
    "loading" to Ai3dState.Preparing(Ai3dStep.LoadingModel),
    "estimating" to Ai3dState.Preparing(Ai3dStep.EstimatingDepth),
    "waiting-computer" to Ai3dState.Preparing(Ai3dStep.WaitingForAnalysisComputer),
    "ready" to Ai3dState.Ready(Ai3dSource.OnDevice),
) + Ai3dReason.entries.map { "unavailable-${it.name}" to Ai3dState.Unavailable(it) }

/** A failure that trying again can get past. A headset too old for stereo can't. */
fun canRetry(state: Ai3dState): Boolean = state is Ai3dState.Unavailable &&
    (state.reason == Ai3dReason.Failed || state.reason == Ai3dReason.DownloadFailed ||
        state.reason == Ai3dReason.NotEnoughSpace)

/** Whether the picture on screen is 3D now. */
fun showingStereo(wanted: Boolean, conversion: Ai3dState?): Boolean =
    wanted && (conversion as? Ai3dState.Ready)?.source == Ai3dSource.OnDevice

/** Where the colour adjustments do nothing: a 3D picture, or one about to turn 3D. */
fun adjustmentsBlocked(wanted: Boolean, state: Ai3dState): Boolean =
    wanted && state !is Ai3dState.Unavailable && state !is Ai3dState.NeedsModel

enum class ViewerBack { StopSlideshow, Leave }

/**
 * Back undoes the last step: a slideshow started from the viewer goes back to
 * the viewer; one the viewer was opened for leaves with it.
 */
fun backAction(inSlideshow: Boolean, openedAsSlideshow: Boolean): ViewerBack =
    if (inSlideshow && !openedAsSlideshow) ViewerBack.StopSlideshow else ViewerBack.Leave

/** Where a step leads. */
sealed interface Step {
    data class Show(val index: Int) : Step
    /** The next page has to arrive first. */
    data object LoadMore : Step
    data object Stay : Step
}

/**
 * [delta] pictures from [index]. Past the last one loaded there may be more
 * ([canLoadMore], or a page on its way, or one that failed and can be retried).
 */
fun step(index: Int, count: Int, canLoadMore: Boolean, delta: Int): Step {
    if (index < 0 || count == 0 || delta == 0) return Step.Stay
    val target = index + delta
    return when {
        target < 0 -> Step.Stay
        target < count -> Step.Show(target)
        canLoadMore -> Step.LoadMore
        else -> Step.Stay
    }
}

/** A finger's sideways travel as a step: leftward brings the next picture. 0 when it wasn't one. */
fun swipeStep(dx: Float, dy: Float, threshold: Float): Int =
    if (abs(dx) >= threshold && abs(dx) > abs(dy) * 1.5f) (if (dx < 0) 1 else -1) else 0

/**
 * A thumbstick scrolls in many small events; they add up to one step, and
 * then pause so that one push is one picture.
 */
class ScrollSteps(private val threshold: Float = 1f, private val restMillis: Long = 350) {
    private var sum = 0f
    private var lastStep = Long.MIN_VALUE

    /** [delta] is positive for rightward; returns 1, -1 or 0. */
    fun add(delta: Float, nowMillis: Long): Int {
        if (lastStep != Long.MIN_VALUE && nowMillis - lastStep < restMillis) {
            sum = 0f
            return 0
        }
        if (delta * sum < 0) sum = 0f
        sum += delta
        if (abs(sum) < threshold) return 0
        val direction = if (sum > 0) 1 else -1
        sum = 0f
        lastStep = nowMillis
        return direction
    }
}

/** Colour adjustments of one picture, the Vision Pro viewer's. */
data class Adjustments(val brightness: Float = 0f, val contrast: Float = 1f, val saturation: Float = 1f) {
    val isDefault: Boolean get() = this == Adjustments()
}

/** Stash's date ("2026-10-01" or a timestamp) in the reader's form; as written when it isn't one. */
fun formatDate(date: String, locale: Locale = Locale.getDefault()): String = try {
    LocalDate.parse(date.take(10)).format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale))
} catch (_: DateTimeParseException) {
    date
}

/** The longest side a picture is decoded at: more than any window shows, within the GPU's and the heap's reach. */
const val VIEWER_MAX_SIDE = 4096

/** Whether the picture was decoded smaller than the file, which the info panel then says. */
fun reducedOnDecode(width: Int, height: Int, decodedWidth: Int, decodedHeight: Int): Boolean =
    width > 0 && height > 0 && maxOf(decodedWidth, decodedHeight) < maxOf(width, height)
