package com.illixion.convolution.ui.viewer

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.quest.depth.DepthSelection
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorState
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dStep
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.DEPTH_MODEL_BYTES
import com.illixion.convolution.ui.contracts.Page
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

private val INTERVALS = listOf(3, 5, 10, 20)
private const val CHROME_MILLIS = 4_000L
private const val SLIDE_FADE_MILLIS = 600
private const val STEP_FADE_MILLIS = 150

private enum class ViewerSheet { Info, Adjust, Model }

/** What one picture's 3D conversion said last. */
private data class Conversion(val id: String, val state: Ai3dState, val processor: DepthSelection.Processor?)

/**
 * One picture at a time, filling the window, and the slideshow over it. The
 * controls lie over the picture and hide; 2D | AI 3D is on every bar.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun ViewerRoute(app: AppContext, page: Page.Viewer) {
    val context = LocalContext.current.applicationContext
    val state by app.stash.stash.collectAsState()
    val settings by app.library.settings.collectAsState()
    LaunchedEffect(state.server) { if (state.server != null) app.stash.show(page.query) }
    val list = state.pictures
    val items = if (state.query == page.query) list.items else emptyList()
    val canLoadMore = list.loading || list.canLoadMore || list.error != null

    val supportsStereo = remember { WindowStereo.supported() }
    val download by DepthModelInstall.state.collectAsState()
    val generation by DepthModelInstall.generation.collectAsState()

    var pictureId by rememberSaveable { mutableStateOf(page.pictureId) }
    var slideshow by rememberSaveable { mutableStateOf(page.slideshow) }
    var paused by rememberSaveable { mutableStateOf(false) }
    var waiting by remember { mutableStateOf(false) }
    var wanted by rememberSaveable {
        mutableStateOf(startsIn3d(supportsStereo, PhotoDepth.installed(context), page.ai3d, page.slideshow,
            settings.ai3dPhotos, settings.ai3dSlideshows))
    }
    // "View in AI 3D" without the model asks to download it straight away.
    val asking = rememberSaveable { mutableStateOf(page.ai3d && supportsStereo && !PhotoDepth.installed(context)) }
    var attempt by rememberSaveable { mutableIntStateOf(0) }
    // A download that failed waits for the person; later pictures don't retry it on their own.
    var blocked by rememberSaveable { mutableStateOf<Ai3dReason?>(null) }
    var conversion by remember { mutableStateOf<Conversion?>(null) }
    var forced by remember { mutableStateOf<String?>(null) }
    var chrome by rememberSaveable { mutableStateOf(!page.slideshow || asking.value) }
    var touched by remember { mutableIntStateOf(0) }
    var sheet by remember { mutableStateOf<ViewerSheet?>(null) }
    var choosingInterval by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    val adjustments = remember { mutableStateMapOf<String, Adjustments>() }
    var reload by remember { mutableIntStateOf(0) }
    var slide by remember { mutableStateOf<Slide?>(null) }
    val shelf = remember { BitmapShelf() }

    val found = items.indexOfFirst { it.id == pictureId }
    val index = if (found >= 0) found else if (pictureId == null && items.isNotEmpty()) 0 else -1
    val picture = items.getOrNull(index)
    val current = picture?.id
    val server = remember(state.server) { state.server?.let { SignedServer(it, app.stash.header) } }
    val zoom = remember(current) { ZoomState() }

    val mine = conversion?.takeIf { it.id == current }
    val installed = remember(generation, mine?.state, download) { PhotoDepth.installed(context) }
    // A download the viewer's 3D started shows in the model panel too.
    val shownDownload = if (download is ModelDownload.Running) download else
        (mine?.state as? Ai3dState.Preparing)?.takeIf { it.step == Ai3dStep.DownloadingModel }
            ?.let { ModelDownload.Running(it.fraction) } ?: download
    val debug = remember { debugStates(DEPTH_MODEL_BYTES) }
    val ai3d = debug.firstOrNull { it.first == forced }?.second
        ?: blocked?.takeIf { wanted }?.let { Ai3dState.Unavailable(it) }
        ?: viewerAi3d(supportsStereo, wanted, mine?.state, installed, shownDownload, DEPTH_MODEL_BYTES)
    val stereoShown = showingStereo(wanted, mine?.state)
    val currentAdjustments = current?.let { adjustments[it] } ?: Adjustments()
    val conversionDone = mine?.state.let { it is Ai3dState.Ready || it is Ai3dState.Unavailable }

    // The download question is moot once the model is here, however it got here.
    LaunchedEffect(installed) { if (installed) asking.value = false }

    // The depth model stays loaded while this viewer shows 3D.
    DisposableEffect(wanted && supportsStereo) {
        val session = if (wanted && supportsStereo) PhotoDepth.open() else null
        onDispose { session?.close() }
    }

    // The picture, and the next one ahead of time. A slideshow in 3D prepares the next depth too.
    LaunchedEffect(current, server, reload) {
        val target = picture ?: return@LaunchedEffect
        if (server == null) return@LaunchedEffect
        slide = Slide(target.id, target.title, shelf.load(server, target.imageUrl))
    }
    val next = if (index >= 0) items.getOrNull(index + 1) else null
    LaunchedEffect(slide?.id, next?.id, server, slideshow, wanted, conversionDone, installed) {
        if (slide?.id != current || next == null || server == null) return@LaunchedEffect
        val bitmap = shelf.load(server, next.imageUrl) ?: return@LaunchedEffect
        if (slideshow && wanted && supportsStereo && installed && conversionDone && blocked == null) {
            try {
                PhotoDepth.estimate(context, bitmap)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // The slide reports it when it is shown.
            }
        }
    }

    fun show(id: String) {
        waiting = false
        pictureId = id
    }

    fun go(delta: Int) {
        when (val target = step(index, items.size, canLoadMore, delta)) {
            is Step.Show -> show(items[target.index].id)
            Step.LoadMore -> {
                waiting = true
                app.stash.loadMorePictures()
            }
            // A slideshow at the end of everything waits there.
            Step.Stay -> if (delta > 0 && slideshow && index >= 0) {
                paused = true
                chrome = true
            }
        }
    }
    LaunchedEffect(items.size, list.loading, list.error) {
        if (!waiting || list.loading) return@LaunchedEffect
        waiting = false
        if (index in 0 until items.lastIndex) pictureId = items[index + 1].id
        else if (slideshow) {
            paused = true
            chrome = true
        }
    }

    fun toggleSlideshow() {
        touched++
        if (slideshow && !paused) {
            paused = true
            return
        }
        if (items.isEmpty()) return
        // From the last picture, a slideshow starts over.
        if (index == items.lastIndex && !canLoadMore) show(items.first().id)
        slideshow = true
        paused = false
        sheet = null
        chrome = false
    }

    fun stopSlideshow() {
        slideshow = false
        paused = false
        chrome = true
    }

    fun leave() {
        when (backAction(slideshow, page.slideshow)) {
            ViewerBack.StopSlideshow -> stopSlideshow()
            ViewerBack.Leave -> app.navigation.back()
        }
    }

    fun select3d(on: Boolean) {
        forced = null
        if (on && showingStereo(wanted, mine?.state)) return
        if (on) {
            attempt++
            blocked = null
            conversion = null
            wanted = true
            zoom.reset()
            if (sheet == ViewerSheet.Adjust) sheet = null
        } else {
            wanted = false
            blocked = null
            conversion = null
        }
    }

    // The slideshow's clock starts when the slide is on screen; a slide's 3D never delays it.
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val onScreen = current != null && slide?.id == current
    val advance by rememberUpdatedState { go(1) }
    LaunchedEffect(slideshow, paused, current, onScreen, settings.slideshowSeconds, waiting, choosingInterval,
        lifecycle.isAtLeast(Lifecycle.State.RESUMED)) {
        if (slideshow && !paused && onScreen && !waiting && !choosingInterval &&
            lifecycle.isAtLeast(Lifecycle.State.RESUMED)) {
            delay(settings.slideshowSeconds * 1000L)
            advance()
        }
    }
    if (slideshow && !paused) {
        val view = LocalView.current
        DisposableEffect(view) {
            val keep = view.keepScreenOn
            view.keepScreenOn = true
            onDispose { view.keepScreenOn = keep }
        }
    }

    // The controls go away after a moment, unless something is waiting on them.
    val focused = LocalWindowInfo.current.isWindowFocused
    val held = sheet != null || choosingInterval || removing || asking.value || (slideshow && paused)
    LaunchedEffect(chrome, touched, held, focused) {
        if (chrome && !held && focused) {
            delay(CHROME_MILLIS)
            chrome = false
        }
    }

    BackHandler(enabled = backAction(slideshow, page.slideshow) == ViewerBack.StopSlideshow) { stopSlideshow() }
    BackHandler(enabled = sheet != null) { sheet = null }

    val focus = remember { FocusRequester() }
    LaunchedEffect(chrome) { runCatching { focus.requestFocus() } }

    Box(
        Modifier.fillMaxSize().testTag("viewer-screen").focusRequester(focus)
            .onPreviewKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                when (event.key) {
                    Key.DirectionLeft, Key.PageUp, Key.MediaPrevious -> go(-1)
                    Key.DirectionRight, Key.PageDown, Key.MediaNext -> go(1)
                    Key.MediaPlayPause -> toggleSlideshow()
                    else -> return@onPreviewKeyEvent false
                }
                true
            }
            .onKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onKeyEvent false
                when (event.key) {
                    Key.Spacebar, Key.Enter, Key.DirectionCenter, Key.NumPadEnter -> {
                        if (slideshow) toggleSlideshow() else chrome = !chrome
                        true
                    }
                    else -> false
                }
            }.focusable(),
    ) {
        PictureStage(
            slide = slide,
            wanted = wanted && supportsStereo && blocked == null,
            attempt = attempt,
            adjustment = if (stereoShown) null else photoColorFilter(currentAdjustments),
            zoom = zoom,
            crossfadeMillis = if (slideshow) SLIDE_FADE_MILLIS else STEP_FADE_MILLIS,
            onConversion = { id, reported, processor ->
                conversion = Conversion(id, reported, processor)
                if (reported is Ai3dState.Unavailable && (reported.reason == Ai3dReason.DownloadFailed ||
                        reported.reason == Ai3dReason.NotEnoughSpace)) blocked = reported.reason
                // Damaged weights were deleted: ask before downloading them again.
                if (reported is Ai3dState.NeedsModel) wanted = false
            },
            modifier = Modifier.fillMaxSize()
                .pictureGestures(zoom, zoomable = !stereoShown, onTap = { chrome = !chrome }, onStep = ::go),
        )

        when {
            picture == null && list.error != null -> ErrorState(stringResource(R.string.viewer_load_failed),
                stringResource(R.string.common_try_again), app.stash::loadMorePictures,
                Modifier.align(Alignment.Center))
            picture == null && (list.loading || !list.loaded) && state.server != null ->
                Spinner(Modifier.align(Alignment.Center))
            picture == null -> EmptyState(stringResource(R.string.viewer_empty), Modifier.align(Alignment.Center))
            onScreen && slide?.bitmap == null -> ErrorState(stringResource(R.string.viewer_load_failed),
                stringResource(R.string.common_try_again), { slide = null; reload++ },
                Modifier.align(Alignment.Center).testTag("viewer-retry"))
            !onScreen -> DelayedSpinner(current, Modifier.align(Alignment.Center))
        }

        if (chrome || picture == null) {
            ViewerTopBar(
                title = picture?.title.orEmpty(),
                position = if (index >= 0) stringResource(R.string.viewer_position, (index + 1).toString(),
                    maxOf(list.total, items.size).toString()) else null,
                onBack = ::leave,
                onInfo = if (picture != null && !slideshow) ({ sheet = ViewerSheet.Info }) else null,
                onTouch = { touched++ },
            )
        }
        if (chrome && picture != null) {
            ViewerBottomBar(
                state = ViewerBarState(
                    ai3d = Ai3dUi(wanted, ai3d),
                    slideshow = slideshow,
                    paused = paused,
                    seconds = settings.slideshowSeconds,
                    canPlay = items.isNotEmpty(),
                    hasPrevious = index > 0,
                    hasNext = !waiting && index >= 0 && (index < items.lastIndex || list.canLoadMore),
                    adjustBlocked = adjustmentsBlocked(wanted && supportsStereo, ai3d),
                ),
                actions = ViewerBarActions(
                    select3d = ::select3d,
                    retry3d = if (wanted && canRetry(ai3d)) ({ select3d(true) }) else null,
                    previous = { go(-1) },
                    toggleSlideshow = ::toggleSlideshow,
                    next = { go(1) },
                    chooseInterval = { choosingInterval = true },
                    adjust = { sheet = if (sheet == ViewerSheet.Adjust) null else ViewerSheet.Adjust },
                    more = { sheet = if (sheet == ViewerSheet.Model) null else ViewerSheet.Model },
                ),
                asking = asking,
                modifier = Modifier.touches { touched++ },
            )
        }
        if (!chrome && (wanted || forced != null) && picture != null) Ai3dMark(ai3d)
    }

    when (sheet) {
        ViewerSheet.Info -> picture?.let { target ->
            SidePanel("convolution-viewer-info", stringResource(R.string.viewer_info), { sheet = null }) {
                val bitmap = slide?.takeIf { it.id == target.id }?.bitmap
                InfoPanelBody(target, bitmap?.width ?: 0, bitmap?.height ?: 0, state.server,
                    mine?.takeIf { stereoShown }?.processor)
            }
        }
        ViewerSheet.Adjust -> current?.let { id ->
            SidePanel("convolution-adjustments", stringResource(R.string.viewer_adjustments), { sheet = null }) {
                AdjustPanelBody(currentAdjustments, adjustmentsBlocked(wanted && supportsStereo, ai3d)) {
                    adjustments[id] = it
                }
            }
        }
        ViewerSheet.Model -> SidePanel("convolution-viewer-model", stringResource(R.string.viewer_model_title),
            { sheet = null }) {
            ModelPanelBody(
                installed = installed,
                download = shownDownload,
                processor = mine?.processor,
                onDownload = { blocked = null; DepthModelInstall.download(context) },
                onCancel = { select3d(false); DepthModelInstall.remove(context) },
                onRemove = { removing = true },
                forced = forced,
                // Debug builds step through every state the control can be in.
                onForce = {
                    val keys = debug.map { it.first }
                    forced = keys[(keys.indexOf(forced ?: "actual") + 1) % keys.size].takeIf { it != "actual" }
                },
            )
        }
        null -> Unit
    }
    if (removing) {
        ConfirmDialog(
            title = stringResource(R.string.viewer_model_remove_title),
            message = stringResource(R.string.viewer_model_remove_message),
            confirmLabel = stringResource(R.string.viewer_model_remove),
            destructive = true,
            onConfirm = {
                removing = false
                select3d(false)
                DepthModelInstall.remove(context)
            },
            onDismiss = { removing = false })
    }
    if (choosingInterval) {
        ChoiceDialog(stringResource(R.string.viewer_interval_title),
            INTERVALS.map { Choice(it.toString(), stringResource(R.string.viewer_interval, it.toString())) },
            settings.slideshowSeconds.toString(),
            onSelect = {
                app.library.updateSettings { copy(slideshowSeconds = it.toInt()) }
                choosingInterval = false
            },
            onDismiss = { choosingInterval = false })
    }
}

/** A spinner that only appears when a picture is slow enough to notice. */
@Composable
private fun DelayedSpinner(key: Any?, modifier: Modifier = Modifier) {
    var visible by remember(key) { mutableStateOf(false) }
    LaunchedEffect(key) {
        delay(300)
        visible = true
    }
    if (visible) Spinner(modifier)
}
