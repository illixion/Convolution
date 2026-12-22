package com.illixion.convolution.ui.viewer

import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.Ai3dControl
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.ai3dReasonText
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.SurfaceColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** A block over the picture, on the scrim that reads against anything behind it. */
@Composable
internal fun Scrim(modifier: Modifier = Modifier, radius: Int = 20, content: @Composable () -> Unit) {
    val scrim = UiSetTheme.colorScheme.onMedia
    Surface(modifier.ownPointer(), colors = SurfaceColors(scrim.container, scrim.content),
        shape = RoundedCornerShape(radius.dp)) { content() }
}

/** Presses on a bar stay on it; they are not presses on the picture. */
private fun Modifier.ownPointer(): Modifier = pointerInput(Unit) { detectTapGestures { } }

/** Calls [onTouch] while a pointer is on this, so the controls don't vanish under it. */
@Composable
internal fun Modifier.touches(onTouch: () -> Unit): Modifier {
    val touch by rememberUpdatedState(onTouch)
    return pointerInput(Unit) {
        var last = 0L
        awaitPointerEventScope {
            while (true) {
                val event = awaitPointerEvent(PointerEventPass.Initial)
                if (event.type != PointerEventType.Press && event.type != PointerEventType.Move &&
                    event.type != PointerEventType.Enter) continue
                val now = event.changes.firstOrNull()?.uptimeMillis ?: continue
                if (now - last > 500) {
                    last = now
                    touch()
                }
            }
        }
    }
}

@Composable
internal fun BoxScope.ViewerTopBar(
    title: String,
    position: String?,
    onBack: () -> Unit,
    onInfo: (() -> Unit)?,
    onTouch: () -> Unit,
) {
    // Not a pointer target itself: a tap beside the buttons is a tap on the picture.
    Box(Modifier.align(Alignment.TopCenter).fillMaxWidth().padding(12.dp)) {
        // Each button on a scrim of its own, so it reads against a bright picture.
        Scrim(Modifier.align(Alignment.CenterStart).touches(onTouch), radius = 24) {
            IconAction(Icons.Regular.ArrowLeft, onClick = onBack, contentDescription = stringResource(R.string.common_back),
                style = ButtonStyle.Secondary, modifier = Modifier.testTag("page-back"))
        }
        if (title.isNotBlank() || position != null) {
            Scrim(Modifier.align(Alignment.Center).padding(horizontal = 72.dp).touches(onTouch), radius = 12) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (title.isNotBlank()) {
                        Text(title, Modifier.weight(1f, fill = false), maxLines = 1, overflow = TextOverflow.Ellipsis,
                            style = UiSetTheme.typography.label)
                        if (position != null) Text("·", style = UiSetTheme.typography.label)
                    }
                    position?.let {
                        Text(it, Modifier.testTag("stash-photo-position"), maxLines = 1,
                            style = UiSetTheme.typography.label)
                    }
                }
            }
        }
        onInfo?.let {
            Scrim(Modifier.align(Alignment.CenterEnd).touches(onTouch), radius = 24) {
                IconAction(Icons.Regular.Info, onClick = it, contentDescription = stringResource(R.string.viewer_info),
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-info"))
            }
        }
    }
}

/** What the bottom bar can be asked for. */
internal class ViewerBarActions(
    val select3d: (Boolean) -> Unit,
    /** Null when there is nothing to try again. */
    val retry3d: (() -> Unit)?,
    val previous: () -> Unit,
    val toggleSlideshow: () -> Unit,
    val next: () -> Unit,
    val chooseInterval: () -> Unit,
    val adjust: () -> Unit,
    val more: () -> Unit,
)

internal data class ViewerBarState(
    val ai3d: Ai3dUi,
    val slideshow: Boolean,
    val paused: Boolean,
    val seconds: Int,
    val canPlay: Boolean,
    val hasPrevious: Boolean,
    val hasNext: Boolean,
    val adjustBlocked: Boolean,
)

/** 2D | AI 3D, the transport, and the viewer's own panels; a slideshow keeps only what it needs. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun BoxScope.ViewerBottomBar(
    state: ViewerBarState,
    actions: ViewerBarActions,
    asking: MutableState<Boolean>,
    modifier: Modifier = Modifier,
) {
    Scrim(modifier.align(Alignment.BottomCenter).padding(12.dp).testTag("viewer-bar"), radius = 24) {
        FlowRow(Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(Modifier.align(Alignment.CenterVertically), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.testTag("stash-photo-ai3d")) {
                    Ai3dControl(state.ai3d, onSelect = actions.select3d, asking = asking)
                }
                actions.retry3d?.let {
                    LabelButton(label = stringResource(R.string.common_try_again), onClick = it,
                        style = ButtonStyle.Secondary, modifier = Modifier.testTag("viewer-ai3d-retry"))
                }
            }
            Row(Modifier.align(Alignment.CenterVertically), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                IconAction(Icons.Regular.PlayPrev, onClick = actions.previous, enabled = state.hasPrevious,
                    contentDescription = stringResource(R.string.viewer_previous), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("viewer-previous"))
                val label = stringResource(when {
                    !state.slideshow -> R.string.viewer_slideshow
                    state.paused -> R.string.common_play
                    else -> R.string.common_pause
                })
                val playing = state.slideshow && !state.paused
                LabelButton(label = label, onClick = actions.toggleSlideshow, enabled = state.canPlay,
                    leadingIcon = {
                        Icon(if (playing) Icons.Regular.Pause else Icons.Regular.Play, contentDescription = null)
                    },
                    modifier = Modifier.widthIn(min = 120.dp).testTag("stash-slideshow-toggle"))
                IconAction(Icons.Regular.PlayNext, onClick = actions.next, enabled = state.hasNext,
                    contentDescription = stringResource(R.string.viewer_next), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("viewer-next"))
            }
            Row(Modifier.align(Alignment.CenterVertically), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                if (state.slideshow) {
                    LabelButton(label = stringResource(R.string.viewer_seconds, state.seconds.toString()),
                        onClick = actions.chooseInterval, style = ButtonStyle.Secondary,
                        modifier = Modifier.testTag("viewer-interval"))
                } else {
                    if (state.adjustBlocked) {
                        Text(stringResource(R.string.viewer_adjust_blocked), style = UiSetTheme.typography.caption,
                            modifier = Modifier.testTag("viewer-adjust-reason"))
                    }
                    LabelButton(label = stringResource(R.string.viewer_adjustments), onClick = actions.adjust,
                        enabled = !state.adjustBlocked, style = ButtonStyle.Secondary,
                        modifier = Modifier.testTag("viewer-adjust"))
                    IconAction(Icons.Regular.MoreHorizontal, onClick = actions.more,
                        contentDescription = stringResource(R.string.viewer_more), style = ButtonStyle.Secondary,
                        modifier = Modifier.testTag("viewer-more"))
                }
            }
        }
    }
}

/**
 * With the controls away, what 3D is doing still shows: preparing, or why not.
 * Nothing once the picture is 3D.
 */
@Composable
internal fun BoxScope.Ai3dMark(state: Ai3dState, modifier: Modifier = Modifier) {
    val text = when (state) {
        is Ai3dState.Preparing -> stringResource(R.string.viewer_mark_preparing)
        is Ai3dState.Unavailable -> stringResource(R.string.viewer_mark_unavailable, ai3dReasonText(state.reason))
        is Ai3dState.NeedsModel -> stringResource(R.string.viewer_mark_model)
        Ai3dState.Available, is Ai3dState.Ready -> return
    }
    Scrim(modifier.align(Alignment.TopCenter).padding(top = 12.dp).testTag("viewer-status"), radius = 12) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            if (state is Ai3dState.Preparing) {
                val colors = UiSetTheme.colorScheme.progress
                CircularProgressIndicator(Modifier.size(Layout.minTarget / 3), color = colors.indicator,
                    strokeWidth = 2.dp, trackColor = colors.track)
            } else {
                Icon(Icons.Regular.Warning, contentDescription = null, modifier = Modifier.size(18.dp))
            }
            Text(text, style = UiSetTheme.typography.bodySmall)
        }
    }
}
