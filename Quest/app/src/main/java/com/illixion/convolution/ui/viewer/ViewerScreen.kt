package com.illixion.convolution.ui.viewer

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.Ai3dControl
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.DEPTH_MODEL_BYTES
import com.illixion.convolution.ui.contracts.Page
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.SurfaceColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import com.illixion.convolution.ui.components.IconAction
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.slider.Slider
import metavrx.uiset.compose.slider.SliderSize
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

private val INTERVALS = listOf(3, 5, 10, 20)

/** One picture at a time, filling the window, and the slideshow over it. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ViewerRoute(app: AppContext, page: Page.Viewer) {
    val state by app.stash.stash.collectAsState()
    LaunchedEffect(state.server) { if (state.server != null) app.stash.show(page.query) }
    val list = state.pictures
    val items = if (state.query == page.query) list.items else emptyList()

    var pictureId by rememberSaveable { mutableStateOf(page.pictureId) }
    var playing by rememberSaveable { mutableStateOf(page.slideshow) }
    var waiting by remember { mutableStateOf(false) }
    var seconds by rememberSaveable { mutableIntStateOf(app.library.settings.value.slideshowSeconds) }
    val context = LocalContext.current
    val supportsStereo = remember { WindowStereo.supported() }
    var stereo by rememberSaveable { mutableStateOf(page.ai3d && supportsStereo && PhotoDepth.installed(context)) }
    var adjusting by rememberSaveable { mutableStateOf(false) }
    var choosingInterval by remember { mutableStateOf(false) }
    var brightness by rememberSaveable { mutableFloatStateOf(0f) }
    var contrast by rememberSaveable { mutableFloatStateOf(1f) }
    var saturation by rememberSaveable { mutableFloatStateOf(1f) }

    val found = items.indexOfFirst { it.id == pictureId }
    val index = if (found >= 0) found else if (pictureId == null && items.isNotEmpty()) 0 else -1
    val picture = items.getOrNull(index)
    var settled by remember(picture?.id, stereo) { mutableStateOf(false) }
    var conversion by remember(picture?.id, stereo) { mutableStateOf<Ai3dState?>(null) }
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()

    // The depth model stays loaded while this viewer shows 3D.
    DisposableEffect(stereo) {
        val session = if (stereo) PhotoDepth.open() else null
        onDispose { session?.close() }
    }

    if (playing) {
        val view = LocalView.current
        DisposableEffect(view) {
            val keep = view.keepScreenOn
            view.keepScreenOn = true
            onDispose { view.keepScreenOn = keep }
        }
    }

    fun advance() {
        when {
            index in 0 until items.lastIndex -> pictureId = items[index + 1].id
            list.loading || list.canLoadMore || list.error != null -> {
                waiting = true
                app.stash.loadMorePictures()
            }
            else -> playing = false
        }
    }
    LaunchedEffect(items.size, list.loading, list.error) {
        if (!waiting || list.loading) return@LaunchedEffect
        waiting = false
        if (index in 0 until items.lastIndex) pictureId = items[index + 1].id else playing = false
    }
    LaunchedEffect(playing, picture?.id, settled, seconds, lifecycle, waiting, choosingInterval) {
        if (playing && settled && !waiting && !choosingInterval && lifecycle.isAtLeast(Lifecycle.State.RESUMED)) {
            delay(seconds * 1000L)
            advance()
        }
    }

    Box(Modifier.fillMaxSize().testTag("viewer-screen")) {
        if (picture != null) {
            ViewerImage(state.server?.let { SignedServer(it, app.stash.header) }, picture.imageUrl, picture.title,
                Modifier.fillMaxSize(), photoColorFilter(brightness, contrast, saturation), stereo,
                onSettled = { settled = true }, onAi3d = { conversion = it })
        } else if (list.error != null) {
            EmptyState(stringResource(R.string.viewer_load_failed), Modifier.align(Alignment.Center),
                actionLabel = stringResource(R.string.common_try_again), onAction = app.stash::loadMorePictures)
        } else if (list.loading || !list.loaded) {
            Spinner(Modifier.align(Alignment.Center))
        }

        val scrim = UiSetTheme.colorScheme.onMedia
        Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().padding(12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            IconAction(Icons.Regular.ArrowLeft, onClick = { app.navigation.back() },
                contentDescription = stringResource(R.string.common_back), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("page-back"))
            Box(Modifier.weight(1f)) {
                picture?.title?.takeIf { it.isNotBlank() }?.let { title ->
                    Surface(colors = SurfaceColors(scrim.container, scrim.content), shape = RoundedCornerShape(8.dp)) {
                        Text(title, Modifier.padding(horizontal = 10.dp, vertical = 4.dp), maxLines = 1,
                            overflow = TextOverflow.Ellipsis)
                    }
                }
            }
            if (index >= 0) Surface(colors = SurfaceColors(scrim.container, scrim.content),
                shape = RoundedCornerShape(8.dp)) {
                Text(stringResource(R.string.viewer_position, (index + 1).toString(),
                    maxOf(list.total, items.size).toString()),
                    Modifier.padding(horizontal = 10.dp, vertical = 4.dp).testTag("stash-photo-position"))
            }
        }

        Surface(Modifier.align(Alignment.BottomCenter).padding(12.dp), colors = SurfaceColors(scrim.container, scrim.content),
            shape = RoundedCornerShape(20.dp)) {
            FlowRow(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                IconAction(Icons.Regular.PlayPrev, onClick = { waiting = false; pictureId = items[index - 1].id },
                    contentDescription = stringResource(R.string.viewer_previous), enabled = index > 0,
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-previous"))
                IconAction(if (playing) Icons.Regular.Pause else Icons.Regular.Play,
                    contentDescription = stringResource(
                        if (playing) R.string.viewer_pause_slideshow else R.string.viewer_play_slideshow),
                    modifier = Modifier.testTag("stash-slideshow-toggle"), enabled = items.isNotEmpty(),
                    onClick = {
                        if (playing) {
                            playing = false
                            waiting = false
                        } else {
                            if (index == items.lastIndex && !list.canLoadMore) pictureId = items.first().id
                            playing = true
                        }
                    })
                IconAction(Icons.Regular.PlayNext, onClick = ::advance,
                    contentDescription = stringResource(R.string.viewer_next),
                    enabled = !waiting && index >= 0 && (index < items.lastIndex || list.canLoadMore),
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-next"))
                LabelButton(label = stringResource(R.string.viewer_seconds, seconds.toString()),
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-interval"),
                    onClick = { choosingInterval = true })
                val ai3d = when {
                    !supportsStereo -> Ai3dState.Unavailable(Ai3dReason.HeadsetSoftware)
                    stereo -> conversion ?: Ai3dState.Preparing(com.illixion.convolution.ui.contracts.Ai3dStep.EstimatingDepth)
                    PhotoDepth.installed(context) -> Ai3dState.Available
                    else -> Ai3dState.NeedsModel(DEPTH_MODEL_BYTES)
                }
                Box(Modifier.testTag("stash-photo-ai3d")) {
                    Ai3dControl(Ai3dUi(stereo, ai3d), onSelect = { on -> stereo = on; if (on) adjusting = false })
                }
                if (!stereo) LabelButton(label = stringResource(R.string.viewer_adjustments),
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-adjust"),
                    onClick = { adjusting = !adjusting })
            }
        }
    }

    if (adjusting && !stereo) {
        SidePanel("convolution-adjustments", stringResource(R.string.viewer_adjustments), { adjusting = false }) {
            Adjustment(stringResource(R.string.viewer_brightness), brightness, -0.5f..0.5f) { brightness = it }
            Adjustment(stringResource(R.string.viewer_contrast), contrast, 0.5f..1.5f) { contrast = it }
            Adjustment(stringResource(R.string.viewer_saturation), saturation, 0f..2f) { saturation = it }
            LabelButton(label = stringResource(R.string.viewer_reset), style = ButtonStyle.Secondary, onClick = {
                brightness = 0f
                contrast = 1f
                saturation = 1f
            })
        }
    }
    if (choosingInterval) {
        ChoiceDialog(stringResource(R.string.viewer_interval_title),
            INTERVALS.map { Choice(it.toString(), stringResource(R.string.viewer_interval, it.toString())) },
            seconds.toString(), onSelect = { seconds = it.toInt(); choosingInterval = false },
            onDismiss = { choosingInterval = false })
    }
}

@Composable
private fun Adjustment(label: String, value: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        Text(label, style = UiSetTheme.typography.bodySmallStrong)
        Slider(value = value, onValueChange = onChange, modifier = Modifier.fillMaxWidth(), contentDescription = label,
            size = SliderSize.Small, valueRange = range)
    }
}
