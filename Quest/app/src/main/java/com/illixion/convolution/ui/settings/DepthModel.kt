package com.illixion.convolution.ui.settings

import android.text.format.Formatter
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.viewer.DepthModelInstall
import com.illixion.convolution.ui.viewer.ModelDownload
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/**
 * The on-device depth model as Settings sees it. The viewer's [DepthModelInstall]
 * does the work, so a download started on either screen shows its progress on both.
 */
internal class DepthModelState(
    val installed: Boolean,
    private val progress: ModelDownload,
    val download: () -> Unit,
    val delete: () -> Unit,
) {
    val downloading get() = progress is ModelDownload.Running
    val fraction get() = (progress as? ModelDownload.Running)?.fraction
    val failure get() = (progress as? ModelDownload.Failed)?.reason
}

@Composable
internal fun rememberDepthModel(): DepthModelState {
    val context = LocalContext.current.applicationContext
    val progress by DepthModelInstall.state.collectAsState()
    val generation by DepthModelInstall.generation.collectAsState()
    val installed = remember(generation, progress) { PhotoDepth.installed(context) }
    return DepthModelState(installed, progress,
        { DepthModelInstall.download(context) }, { DepthModelInstall.remove(context) })
}

/** The model's size and state, with Download or Delete. [onDelete] runs before it goes. */
@Composable
internal fun DepthModelCard(model: DepthModelState, onDelete: () -> Unit) {
    val context = LocalContext.current
    val size = Formatter.formatShortFileSize(context, PhotoDepth.MODEL_BYTES)
    var deleting by remember { mutableStateOf(false) }
    SettingsCard(stringResource(R.string.settings_model)) {
        Note(if (model.installed) stringResource(R.string.settings_model_installed, size)
            else stringResource(R.string.settings_model_missing, size))
        Note(stringResource(R.string.settings_model_about, PhotoDepth.MODEL_CREDIT))
        if (model.downloading) {
            ProgressBar(model.fraction, Modifier.testTag("settings-model-progress"))
            Note(stringResource(R.string.common_downloading, ((model.fraction ?: 0f) * 100).toInt().toString()))
        }
        model.failure?.let {
            Problem(stringResource(if (it == AI3DUnavailable.NotEnoughSpace) R.string.common_ai3d_no_space
                else R.string.common_ai3d_download_failed), Modifier.testTag("settings-model-error"))
        }
        Actions {
            if (!model.installed) LabelButton(label = stringResource(R.string.common_download),
                enabled = !model.downloading, modifier = Modifier.testTag("settings-model-download"),
                onClick = model.download)
            else LabelButton(label = stringResource(R.string.settings_model_delete), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("settings-model-delete"), onClick = { deleting = true })
        }
    }
    if (deleting) ConfirmDialog(
        title = stringResource(R.string.settings_model_delete_title),
        message = stringResource(R.string.settings_model_delete_message, size),
        confirmLabel = stringResource(R.string.settings_model_delete),
        destructive = true,
        onConfirm = { deleting = false; onDelete(); model.delete() },
        onDismiss = { deleting = false },
    )
}
