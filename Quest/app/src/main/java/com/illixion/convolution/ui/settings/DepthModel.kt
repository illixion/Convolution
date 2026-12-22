package com.illixion.convolution.ui.settings

import android.content.Context
import android.text.format.Formatter
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.PhotoDepthUnavailable
import com.illixion.convolution.R
import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.ProgressBar
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/** The on-device depth model as Settings sees it: whether it is here, and what is happening to it. */
internal class DepthModelState(private val context: Context, private val scope: CoroutineScope) {
    var installed by mutableStateOf(PhotoDepth.installed(context))
        private set
    var downloading by mutableStateOf(false)
        private set
    var fraction by mutableStateOf<Float?>(null)
        private set
    var failure by mutableStateOf<AI3DUnavailable?>(null)
        private set

    /** Downloads it. The download itself outlives the page; [onFailed] hears about one that didn't work. */
    fun download(onFailed: () -> Unit = {}) {
        if (downloading || installed) return
        downloading = true
        failure = null
        scope.launch {
            try {
                PhotoDepth.install(context) { fraction = it.fraction }
            } catch (e: PhotoDepthUnavailable) {
                failure = e.reason
                onFailed()
            } finally {
                downloading = false
                fraction = null
                installed = PhotoDepth.installed(context)
            }
        }
    }

    fun delete() {
        scope.launch {
            PhotoDepth.remove(context)
            installed = PhotoDepth.installed(context)
        }
    }
}

@Composable
internal fun rememberDepthModel(): DepthModelState {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    return remember { DepthModelState(context.applicationContext, scope) }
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
                onClick = { model.download() })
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
