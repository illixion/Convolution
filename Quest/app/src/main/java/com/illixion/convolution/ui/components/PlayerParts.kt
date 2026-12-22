package com.illixion.convolution.ui.components

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.Chapter
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.QualityReason
import com.illixion.convolution.data.Severity
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.contracts.PLAYBACK_SPEEDS
import com.illixion.convolution.ui.contracts.PlaybackInfoUi
import com.illixion.convolution.ui.contracts.QualityUi
import com.illixion.convolution.ui.contracts.TrackUi
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.slider.Slider
import metavrx.uiset.compose.slider.SliderSize
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The position slider with its times; chapter marks under the track. */
@Composable
fun Scrubber(
    positionSeconds: Double,
    durationSeconds: Double,
    onSeek: (Double) -> Unit,
    modifier: Modifier = Modifier,
    chapters: List<Chapter> = emptyList(),
    enabled: Boolean = true,
) {
    var dragging by remember { mutableStateOf<Float?>(null) }
    val duration = durationSeconds.toFloat().coerceAtLeast(1f)
    val shown = dragging ?: positionSeconds.toFloat().coerceIn(0f, duration)
    Column(modifier.fillMaxWidth().testTag("player-scrubber")) {
        Slider(value = shown, onValueChange = { dragging = it }, modifier = Modifier.fillMaxWidth(),
            contentDescription = stringResource(R.string.common_position), size = SliderSize.Small,
            enabled = enabled && durationSeconds > 0,
            onValueChangeFinished = {
                dragging?.let { onSeek(it.toDouble()) }
                dragging = null
            }, valueRange = 0f..duration)
        if (chapters.size > 1) {
            val mark = UiSetTheme.colorScheme.background.content.secondary
            Canvas(Modifier.fillMaxWidth().padding(horizontal = 8.dp).height(4.dp)) {
                chapters.drop(1).forEach {
                    val x = (it.startSeconds / duration).toFloat().coerceIn(0f, 1f) * size.width
                    drawRect(mark, Offset(x, 0f), Size(2.dp.toPx(), size.height))
                }
            }
        }
        Row(Modifier.fillMaxWidth()) {
            Text(clock(shown.toDouble()), style = UiSetTheme.typography.caption)
            Spacer(Modifier.weight(1f))
            Text(clock(durationSeconds), style = UiSetTheme.typography.caption)
        }
    }
}

/**
 * The 2D | AI 3D switch (2D | 3D for a source that already is). It never claims
 * 3D while the picture is 2D, and says beside itself why 3D can't be had.
 * [onSelect] is called with true after the person agreed to any download.
 */
@Composable
fun Ai3dControl(
    ai3d: Ai3dUi,
    onSelect: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    /** A short reason beside the buttons, such as why AI 3D is off. */
    note: String? = null,
    stereoSource: Boolean = false,
    /** False where the source can only be shown in 3D, so 2D is not offered. */
    flatEnabled: Boolean = true,
    /**
     * Whether the download question is open. A host that hides its controls holds
     * this, so it can keep them while the question is up, or ask it at once.
     */
    asking: MutableState<Boolean> = rememberSaveable { mutableStateOf(false) },
) {
    var asked by asking
    val state = ai3d.state
    val on = if (stereoSource) ai3d.wanted else ai3d.wanted && state is Ai3dState.Ready
    val unavailable = !stereoSource && state is Ai3dState.Unavailable
    val label = stringResource(if (stereoSource) R.string.common_3d else R.string.common_ai_3d)
    Row(modifier.testTag("ai3d-control"), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            LabelButton(label = stringResource(R.string.common_2d), onClick = { onSelect(false) }, enabled = flatEnabled,
                style = if (!on) ButtonStyle.Primary else ButtonStyle.Secondary, modifier = Modifier.testTag("ai3d-off"))
            LabelButton(label = label, enabled = !unavailable, modifier = Modifier.testTag("ai3d-on"),
                style = if (on) ButtonStyle.Primary else ButtonStyle.Secondary,
                onClick = { if (!stereoSource && state is Ai3dState.NeedsModel) asked = true else onSelect(true) })
        }
        note?.let {
            Text(it, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.background.content.secondary, modifier = Modifier.testTag("ai3d-reason"))
        }
        if (!stereoSource) when (state) {
            is Ai3dState.NeedsModel -> Icon(Icons.Regular.Download,
                contentDescription = stringResource(R.string.common_download_first), modifier = Modifier.size(18.dp))
            is Ai3dState.Preparing -> {
                val colors = UiSetTheme.colorScheme.progress
                val fraction = state.fraction
                if (fraction == null) CircularProgressIndicator(Modifier.size(18.dp), color = colors.indicator,
                    strokeWidth = 2.dp, trackColor = colors.track)
                else CircularProgressIndicator(progress = { fraction }, modifier = Modifier.size(18.dp),
                    color = colors.indicator, strokeWidth = 2.dp, trackColor = colors.track)
                Text(ai3dStepText(state.step), style = UiSetTheme.typography.bodySmall)
            }
            is Ai3dState.Unavailable -> Text(ai3dReasonText(state.reason), style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.background.content.secondary, modifier = Modifier.testTag("ai3d-reason"))
            Ai3dState.Available, is Ai3dState.Ready -> Unit
        }
    }
    if (asked && state is Ai3dState.NeedsModel) {
        ConfirmDialog(
            title = stringResource(R.string.common_download_model_title),
            message = stringResource(R.string.common_download_model_message, (state.bytes / (1024 * 1024)).toString()),
            confirmLabel = stringResource(R.string.common_download),
            onConfirm = { asked = false; onSelect(true) },
            onDismiss = { asked = false })
    }
}

/** At the top of a player: how this title is reaching the headset. */
@Composable
fun PlaybackInfoChip(info: PlaybackInfoUi, onClick: () -> Unit, modifier: Modifier = Modifier, lines: List<String>? = null) {
    val issue = info.severity == Severity.Issue
    Surface(modifier.testTag("player-info-chip"), colors = panelColors(),
        shape = RoundedCornerShape(16.dp), onClick = onClick) {
        Row(Modifier.padding(horizontal = 14.dp, vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Icon(if (issue) Icons.Regular.Warning else Icons.Regular.Info, contentDescription = null,
                modifier = Modifier.size(20.dp),
                tint = if (issue) UiSetTheme.colorScheme.warning.content else UiSetTheme.colorScheme.background.content.icon)
            Column {
                (lines ?: infoLines(info)).forEachIndexed { index, line ->
                    Text(line, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        style = if (index == 0) UiSetTheme.typography.bodySmallStrong else UiSetTheme.typography.caption)
                }
            }
        }
    }
}

@Composable
fun InfoSection(title: String, lines: List<String>) {
    if (lines.isEmpty()) return
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, style = UiSetTheme.typography.bodySmallStrong)
        lines.forEach { Text(it, style = UiSetTheme.typography.bodySmall) }
    }
}

/** The whole story, for a [SidePanel]. */
@Composable
fun ColumnScope.PlaybackInfoPanel(info: PlaybackInfoUi) {
    InfoSection(methodText(info.method, info.offline), listOfNotNull(info.conversions?.let {
        stringResource(R.string.common_info_converted_to, it)
    }))
    InfoSection(stringResource(R.string.common_info_why), info.reasons.map { reasonText(it) })
    InfoSection(stringResource(R.string.common_info_notes), info.notes.mapNotNull { noteText(it) })
    info.video?.let { video ->
        InfoSection(stringResource(R.string.common_info_picture), listOf(listOf(codecText(video.codec),
            "${video.width}×${video.height}", "${video.bitDepth}-bit", rangeText(video.range))
            .filter(String::isNotEmpty).joinToString(" · ")))
    }
    info.audio?.let { audio ->
        InfoSection(stringResource(R.string.common_info_audio), listOf(listOf(codecText(audio.codec),
            channelsText("", audio.channels)).filter(String::isNotEmpty).joinToString(" · ")))
    }
}

/** Audio or subtitle tracks, for a [SidePanel]. Subtitles get an "Off" row (-1). */
@Composable
fun ColumnScope.TrackPicker(
    tracks: List<TrackUi>,
    onSelect: (Int) -> Unit,
    subtitles: Boolean = false,
    /** Added to a row's second line. */
    extra: @Composable (TrackUi) -> String? = { null },
    /** A disabled row stays listed; [extra] says why. */
    enabled: (TrackUi) -> Boolean = { true },
) {
    if (subtitles) {
        OptionRow(stringResource(R.string.common_subtitles_off), selected = tracks.none { it.selected },
            onClick = { onSelect(-1) }, modifier = Modifier.testTag("track-off"))
    }
    tracks.forEach { track ->
        val details = buildList {
            if (!subtitles) {
                add(codecText(track.codec))
                add(channelsText(track.layout, track.channels))
                if (track.objectAudio) add(stringResource(R.string.common_object_audio))
                if (track.converted) add(stringResource(R.string.common_server_converts))
            } else {
                add(codecText(track.codec))
            }
        }
        val line = (details + listOfNotNull(extra(track))).filter(String::isNotEmpty).joinToString(" · ")
        OptionRow(
            title = if (track.burnIn) stringResource(R.string.common_burned_in, track.name) else track.name,
            subtitle = line.ifEmpty { null }, selected = track.selected, onClick = { onSelect(track.index) },
            modifier = Modifier.testTag("track-${track.index}"), enabled = enabled(track))
    }
}

/** Quality levels, each saying when the server would convert, for a [SidePanel]. */
@Composable
fun ColumnScope.QualityPicker(
    qualities: List<QualityUi>,
    onSelect: (StreamQuality) -> Unit,
    /** What the level costs this title; null keeps the short form. */
    cost: @Composable (QualityUi) -> String? = { null },
) {
    qualities.forEach { level ->
        val line = cost(level) ?: when {
            level.method == null -> null
            level.method == com.illixion.convolution.data.StreamMethod.VideoTranscode && level.height != null ->
                // A server that can't encode HEVC keeps less of the picture at a low bitrate.
                if (level.fallbackHeight != null && level.fallbackHeight != level.height) stringResource(
                    R.string.common_quality_converts_range, level.fallbackHeight.toString(), level.height.toString())
                else stringResource(R.string.common_quality_converts, level.height.toString())
            else -> methodText(level.method)
        }
        OptionRow(qualityText(level.quality), selected = level.selected, subtitle = line,
            onClick = { onSelect(level.quality) }, modifier = Modifier.testTag("quality-${level.quality.wire}"))
    }
}

@Composable
fun ColumnScope.SpeedPicker(speed: Float, onSelect: (Float) -> Unit) {
    PLAYBACK_SPEEDS.forEach { choice ->
        OptionRow(if (choice == 1f) stringResource(R.string.common_speed_normal) else speedLabel(choice),
            selected = choice == speed, onClick = { onSelect(choice) },
            modifier = Modifier.testTag("speed-${speedLabel(choice)}"))
    }
}

/** The latest change in quality, if stalls forced it and the person has not yet dismissed it. */
fun stepDownToSay(events: List<QualityEvent>, dismissedAtMillis: Long): QualityEvent? =
    events.lastOrNull()?.takeIf { it.applied && it.reason == QualityReason.Stalled && it.atMillis != dismissedAtMillis }

/**
 * A step down in quality is never silent: it is proposed, or told with a way
 * back, and stays until answered or dismissed.
 */
@Composable
fun QualityBanner(
    events: List<QualityEvent>,
    proposal: QualityEvent?,
    onAccept: () -> Unit,
    onReject: () -> Unit,
    onRestore: (StreamQuality) -> Unit,
    modifier: Modifier = Modifier,
    dismissedAt: MutableState<Long> = rememberSaveable { mutableStateOf(0L) },
) {
    var dismissed by dismissedAt
    if (proposal != null) {
        Banner(withSoundNotes(stringResource(R.string.common_quality_proposal, qualityText(proposal.to)), proposal),
            modifier.testTag("quality-proposal"),
            actionLabel = stringResource(R.string.common_quality_lower), onAction = onAccept,
            dismissLabel = stringResource(R.string.common_keep_current), onDismiss = onReject)
        return
    }
    val applied = stepDownToSay(events, dismissed) ?: return
    val restore = if (applied.from == StreamQuality.Auto || applied.from == StreamQuality.Original)
        stringResource(R.string.common_quality_restore)
    else stringResource(R.string.common_quality_restore_to, qualityText(applied.from))
    Banner(withSoundNotes(stringResource(R.string.common_quality_banner, qualityText(applied.to)), applied),
        modifier.testTag("quality-banner"),
        actionLabel = restore, onAction = { onRestore(applied.from) },
        dismissLabel = stringResource(R.string.common_dismiss), onDismiss = { dismissed = applied.atMillis })
}

/** [message], and what the change in [event] costs the sound. */
@Composable
private fun withSoundNotes(message: String, event: QualityEvent): String {
    val sound = event.stream?.notes.orEmpty()
        .filter { it == PlaybackNote.AudioLossy || it == PlaybackNote.AudioDownmixed }
        .mapNotNull { noteText(it) }
    return (listOf(message) + sound.map { "$it." }).joinToString(" ")
}

/** The playing title along the bottom of the app's window. */
@Composable
fun MiniPlayerBar(
    title: String,
    positionSeconds: Double,
    durationSeconds: Double,
    paused: Boolean,
    onToggle: () -> Unit,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(modifier.fillMaxWidth().testTag("mini-player"), colors = panelColors(),
        shape = RoundedCornerShape(16.dp)) {
        Column {
            Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                IconAction(if (paused) Icons.Regular.Play else Icons.Regular.Pause, onClick = onToggle,
                    contentDescription = stringResource(if (paused) R.string.common_play else R.string.common_pause),
                    modifier = Modifier.testTag("mini-toggle"))
                Text(title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = UiSetTheme.typography.label)
                Text("${clock(positionSeconds)} / ${clock(durationSeconds)}", style = UiSetTheme.typography.caption,
                    color = UiSetTheme.colorScheme.background.content.secondary)
                LabelButton(label = stringResource(R.string.common_player), onClick = onOpen,
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("mini-open"))
            }
            if (durationSeconds > 0) ProgressBar((positionSeconds / durationSeconds).toFloat(), Modifier.fillMaxWidth().height(2.dp))
        }
    }
}
