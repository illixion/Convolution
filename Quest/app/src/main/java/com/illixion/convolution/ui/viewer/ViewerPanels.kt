package com.illixion.convolution.ui.viewer

import android.text.format.Formatter
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.data.StashPicture
import com.illixion.convolution.quest.depth.DepthSelection
import com.illixion.convolution.ui.components.InfoSection
import com.illixion.convolution.ui.components.OptionRow
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ai3dReasonText
import com.illixion.convolution.ui.contracts.Ai3dReason
import java.net.URI
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.slider.Slider
import metavrx.uiset.compose.slider.SliderSize
import metavrx.uiset.compose.theme.UiSetTheme

/** Name, size, date and where it is from. */
@Composable
internal fun ColumnScope.InfoPanelBody(
    picture: StashPicture,
    decodedWidth: Int,
    decodedHeight: Int,
    server: String?,
    processor: DepthSelection.Processor?,
) {
    InfoSection(stringResource(R.string.viewer_name),
        listOf(picture.title.ifBlank { stringResource(R.string.viewer_untitled) }))
    if (picture.width > 0 && picture.height > 0) {
        val lines = buildList {
            add(stringResource(R.string.viewer_dimensions, picture.width.toString(), picture.height.toString()))
            // Said, not silent: a picture too large to decode whole is reduced.
            if (decodedWidth > 0 && reducedOnDecode(picture.width, picture.height, decodedWidth, decodedHeight)) {
                add(stringResource(R.string.viewer_decoded, decodedWidth.toString(), decodedHeight.toString()))
            }
        }
        InfoSection(stringResource(R.string.viewer_size), lines)
    }
    if (picture.date.isNotBlank()) InfoSection(stringResource(R.string.viewer_date), listOf(formatDate(picture.date)))
    val host = server?.let { runCatching { URI(it).authority }.getOrNull() ?: it }
    host?.let { InfoSection(stringResource(R.string.viewer_source), listOf(stringResource(R.string.viewer_source_stash, it))) }
    processor?.let { InfoSection(stringResource(R.string.common_ai_3d), listOf(processorText(it))) }
}

@Composable
private fun processorText(processor: DepthSelection.Processor) = stringResource(
    if (processor == DepthSelection.Processor.GPU) R.string.viewer_processor_gpu else R.string.viewer_processor_cpu)

@Composable
internal fun ColumnScope.AdjustPanelBody(
    adjustments: Adjustments,
    blocked: Boolean,
    onChange: (Adjustments) -> Unit,
) {
    if (blocked) {
        Text(stringResource(R.string.viewer_adjust_blocked_reason), style = UiSetTheme.typography.bodySmall,
            modifier = Modifier.testTag("viewer-adjust-reason"))
    }
    Adjustment(stringResource(R.string.viewer_brightness), adjustments.brightness, -0.5f..0.5f, !blocked) {
        onChange(adjustments.copy(brightness = it))
    }
    Adjustment(stringResource(R.string.viewer_contrast), adjustments.contrast, 0.5f..1.5f, !blocked) {
        onChange(adjustments.copy(contrast = it))
    }
    Adjustment(stringResource(R.string.viewer_saturation), adjustments.saturation, 0f..2f, !blocked) {
        onChange(adjustments.copy(saturation = it))
    }
    LabelButton(label = stringResource(R.string.viewer_reset), style = ButtonStyle.Secondary,
        enabled = !blocked && !adjustments.isDefault, onClick = { onChange(Adjustments()) },
        modifier = Modifier.testTag("viewer-adjust-reset"))
}

@Composable
private fun Adjustment(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    enabled: Boolean,
    onChange: (Float) -> Unit,
) {
    Column(Modifier.fillMaxWidth()) {
        Text(label, style = UiSetTheme.typography.bodySmallStrong)
        Slider(value = value, onValueChange = onChange, modifier = Modifier.fillMaxWidth(), contentDescription = label,
            size = SliderSize.Small, valueRange = range, enabled = enabled)
    }
}

/** The depth model AI 3D runs on: what it is, whether it is here, and getting or removing it. */
@Composable
internal fun ColumnScope.ModelPanelBody(
    installed: Boolean,
    download: ModelDownload,
    processor: DepthSelection.Processor?,
    onDownload: () -> Unit,
    onCancel: () -> Unit,
    onRemove: () -> Unit,
    /** Debug builds: the state forced on the control, and the next one. */
    forced: String?,
    onForce: () -> Unit,
) {
    val context = LocalContext.current
    val size = Formatter.formatShortFileSize(context, PhotoDepth.MODEL_BYTES)
    val running = download as? ModelDownload.Running
    val status = when {
        running != null -> running.fraction?.let {
            stringResource(R.string.common_downloading, (it * 100).toInt().toString())
        } ?: stringResource(R.string.common_download_waiting)
        installed -> stringResource(R.string.viewer_model_installed, size)
        else -> stringResource(R.string.viewer_model_missing, size)
    }
    InfoSection(stringResource(R.string.viewer_model_name),
        listOfNotNull(PhotoDepth.MODEL_CREDIT, status, processor?.let { processorText(it) }))
    if (running != null) ProgressBar(running.fraction, Modifier.fillMaxWidth().testTag("viewer-model-progress"))
    (download as? ModelDownload.Failed)?.let {
        Text(ai3dReasonText(reasonOf(it.reason)), style = UiSetTheme.typography.bodySmall,
            color = UiSetTheme.colorScheme.negative.content, modifier = Modifier.testTag("viewer-model-error"))
    }
    InfoSection(stringResource(R.string.viewer_model_privacy_title),
        listOf(stringResource(R.string.viewer_model_private)))
    when {
        running != null -> LabelButton(label = stringResource(R.string.common_cancel_download), onClick = onCancel,
            style = ButtonStyle.Secondary, modifier = Modifier.fillMaxWidth().testTag("viewer-model-cancel"))
        installed -> LabelButton(label = stringResource(R.string.viewer_model_remove), onClick = onRemove,
            style = ButtonStyle.Secondary, modifier = Modifier.fillMaxWidth().testTag("viewer-model-remove"))
        else -> LabelButton(label = stringResource(R.string.viewer_model_download), onClick = onDownload,
            modifier = Modifier.fillMaxWidth().testTag("viewer-model-download"))
    }
    if (BuildConfig.DEBUG) {
        OptionRow(stringResource(R.string.viewer_debug_state), selected = false, subtitle = forced ?: "actual",
            onClick = onForce, modifier = Modifier.testTag("viewer-debug-state"))
    }
}

private fun reasonOf(reason: AI3DUnavailable): Ai3dReason = when (reason) {
    AI3DUnavailable.DownloadFailed -> Ai3dReason.DownloadFailed
    AI3DUnavailable.NotEnoughSpace -> Ai3dReason.NotEnoughSpace
    else -> Ai3dReason.Failed
}
