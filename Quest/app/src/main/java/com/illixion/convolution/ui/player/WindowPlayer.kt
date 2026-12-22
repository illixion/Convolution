package com.illixion.convolution.ui.player

import android.util.Log
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.theme.flat
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The player in a window: the picture with everything else over it. */
@Composable
fun WindowPlayer(
    controller: PlayerController,
    host: PlaybackSession.Host,
    onSurface: (SurfaceView) -> Unit,
    presentation: PresentationActions,
) {
    val state = controller.state()
    val session = controller.session
    BackHandler { if (state.panel != null) controller.closePanel() else presentation.leave() }
    WindowPlayerScreen(state, controller, presentation,
        video = { modifier ->
            val packing = state.packing
            key(session) {
                AndroidView(modifier = modifier.testTag("player-video"), factory = { context ->
                    SurfaceView(context).also { view ->
                        onSurface(view)
                        view.holder.setFixedSize(session.videoWidth(), session.videoHeight())
                        view.holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) {
                                session.attach(host, holder.surface, null)
                                session.resumeVideo()
                                Log.i("ConvolutionPanels", "home_surface_ready stereo=" + (session.packing() != 0))
                            }
                            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                            override fun surfaceDestroyed(holder: SurfaceHolder) { session.detach(host) }
                        })
                    }
                }, update = { view -> WindowStereo.apply(view, packing) })
            }
        },
        captions = { inset -> Captions(session, state.settings.subtitleSize, inset) })
}

/** Stateless: [video] and [captions] fill the picture's own rectangle. */
@Composable
fun WindowPlayerScreen(
    state: PlayerViewState,
    callbacks: PlayerCallbacks,
    presentation: PresentationActions,
    video: @Composable (Modifier) -> Unit,
    captions: @Composable BoxScope.(Dp) -> Unit,
    modifier: Modifier = Modifier,
) {
    val failed = state.error != null
    val stay = controlsStay(state.settings.autoHideControls, state.paused, state.panel != null, failed, state.opening)
    var hidden by remember { mutableStateOf(false) }
    var touches by remember { mutableIntStateOf(0) }
    val touch: () -> Unit = { hidden = false; touches++ }
    LaunchedEffect(stay, touches) {
        hidden = false
        if (!stay) {
            delay(CONTROLS_HIDE_MILLIS)
            hidden = true
        }
    }
    val visible = stay || !hidden
    var transportHeight by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val surface = UiSetTheme.colorScheme.background.container.flat

    BoxWithConstraints(modifier.fillMaxSize().background(surface).pointerInput(Unit) {
        // A pointer that moves shows the controls; one resting in place, or jittering, doesn't keep them up.
        var last: Offset? = null
        val slop = 12.dp.toPx()
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                if (event.type != PointerEventType.Move || event.changes.any { it.pressed }) continue
                val at = event.changes.firstOrNull()?.position ?: continue
                val previous = last
                if (previous == null || (at - previous).getDistance() > slop) {
                    last = at
                    if (previous != null) touch()
                }
            }
        }
    }) {
        val aspect = state.decoded?.aspect?.takeIf { it > 0 } ?: 16f / 9f
        val wide = maxWidth / maxHeight > aspect
        val pictureWidth = if (wide) maxHeight * aspect else maxWidth
        val pictureHeight = if (wide) maxHeight else maxWidth / aspect
        video(Modifier.align(Alignment.Center).size(pictureWidth, pictureHeight))
        // Presses on the picture show and hide the controls; presses on them are theirs.
        Box(Modifier.fillMaxSize().testTag("player-surface")
            .clickable(remember { MutableInteractionSource() }, indication = null) {
                if (visible && !stay) hidden = true else touch()
            })
        val inset = if (visible) with(density) {
            val below = (maxHeight - pictureHeight) / 2
            (transportHeight.toDp() - below).coerceAtLeast(0.dp)
        } else 0.dp
        Box(Modifier.align(Alignment.Center).size(pictureWidth, pictureHeight)) { captions(inset) }

        if (!failed && (state.opening || state.buffering)) {
            LoadingMark(state.opening, Modifier.align(Alignment.Center))
        }

        Column(Modifier.align(Alignment.TopCenter).fillMaxWidth()) {
            if (visible) TopBar(state, callbacks, presentation, Modifier.keepAwake(touch))
            PlayerBanners(state, callbacks, Modifier.align(Alignment.CenterHorizontally).widthIn(max = 720.dp)
                .padding(horizontal = 12.dp, vertical = 8.dp))
            PreparingAi3dCard(state, Modifier.align(Alignment.CenterHorizontally))
        }

        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            Column(Modifier.align(Alignment.End).padding(horizontal = 16.dp, vertical = 8.dp),
                horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                state.upNext?.let { UpNextView(it, callbacks::playNext, callbacks::cancelUpNext) }
                state.skip?.takeIf { !failed }?.let { offer ->
                    LabelButton(label = skipLabel(offer.kind), onClick = callbacks.playback::skipSegment,
                        modifier = Modifier.testTag("player-skip"))
                }
            }
            if (visible) {
                PlayerTransport(state, callbacks, presentation,
                    Modifier.onSizeChanged { transportHeight = it.height }
                        .background(Brush.verticalGradient(listOf(Color.Transparent, surface.copy(alpha = 0.92f))))
                        .keepAwake(touch).padding(horizontal = 16.dp, vertical = 12.dp))
            }
        }

        state.error?.let { error ->
            PlaybackErrorCard(error, state.now, Modifier.align(Alignment.Center), callbacks.playback::retry,
                callbacks.playback::convertOnServer, presentation.close)
        }
        PlayerPanelHost(state, callbacks)
    }
}

/** Pressing anything on the controls keeps them up. */
private fun Modifier.keepAwake(touch: () -> Unit): Modifier = pointerInput(Unit) {
    awaitPointerEventScope {
        while (true) {
            val event = awaitPointerEvent(PointerEventPass.Initial)
            if (event.type == PointerEventType.Press) touch()
        }
    }
}

@Composable
private fun TopBar(state: PlayerViewState, callbacks: PlayerCallbacks, presentation: PresentationActions,
                   modifier: Modifier) {
    val surface = UiSetTheme.colorScheme.background.container.flat
    Row(modifier.fillMaxWidth()
        .background(Brush.verticalGradient(listOf(surface.copy(alpha = 0.92f), Color.Transparent)))
        .padding(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        IconAction(Icons.Regular.ChevronLeft, stringResource(R.string.player_library), presentation.leave,
            Modifier.testTag("player-library"), ButtonStyle.Secondary)
        Text(state.title, Modifier.weight(1f), style = UiSetTheme.typography.title, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
        InfoChip(state, callbacks, Modifier.widthIn(max = 420.dp))
    }
}
