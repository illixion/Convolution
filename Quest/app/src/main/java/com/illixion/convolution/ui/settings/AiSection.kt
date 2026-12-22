package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.AnalysisSettings
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.data.AppSettings
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.SettingSwitchRow
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.contracts.AppContext

/** AI 3D, the analysis computer and what it adds. */
@Composable
internal fun AiSection(app: AppContext) {
    val context = LocalContext.current
    val settings by app.library.settings.collectAsState()
    val model = rememberDepthModel()
    val stereo = remember { WindowStereo.supported() }
    val hdrDisplay = remember { AnalysisSettings.displayIsHdr(context) }
    // The switch waiting for the download the person was asked about.
    var asking by remember { mutableStateOf<(AppSettings.(Boolean) -> AppSettings)?>(null) }
    // The switch turned on for a download in progress.
    var turnedOn by remember { mutableStateOf<(AppSettings.(Boolean) -> AppSettings)?>(null) }

    fun set(change: AppSettings.(Boolean) -> AppSettings, on: Boolean) =
        app.library.updateSettings { change(on) }

    // A download that fails takes its switch back off.
    LaunchedEffect(model.failure, turnedOn) {
        val change = turnedOn
        if (model.failure != null && change != null) {
            set(change, false)
            turnedOn = null
        }
    }

    fun toggle(change: AppSettings.(Boolean) -> AppSettings, on: Boolean) {
        // AI 3D with no model would do nothing, so ask for it first.
        if (on && !model.installed && !model.downloading) asking = change else set(change, on)
    }

    SettingsCard(stringResource(R.string.common_ai_3d)) {
        val missing = !model.installed && !model.downloading
        val unsupported = stringResource(R.string.common_ai3d_headset_software)
        val needsModel = stringResource(R.string.settings_ai_needs_model)
        fun summary(on: Boolean, normal: String) = when {
            !stereo -> unsupported
            on && missing -> needsModel
            else -> normal
        }
        SettingSwitchRow(stringResource(R.string.settings_ai_photos), settings.ai3dPhotos && stereo,
            { toggle({ copy(ai3dPhotos = it) }, it) }, Modifier.testTag("settings-ai-photos"),
            summary = summary(settings.ai3dPhotos, stringResource(R.string.settings_ai_photos_summary)),
            enabled = stereo)
        SettingSwitchRow(stringResource(R.string.settings_ai_slideshows), settings.ai3dSlideshows && stereo,
            { toggle({ copy(ai3dSlideshows = it) }, it) }, Modifier.testTag("settings-ai-slideshows"),
            summary = summary(settings.ai3dSlideshows, stringResource(R.string.settings_ai_slideshows_summary)),
            enabled = stereo)
        // Not built yet, and says so rather than taking a switch that does nothing.
        SettingSwitchRow(stringResource(R.string.settings_ai_videos), false, {},
            Modifier.testTag("settings-ai-videos"), summary = stringResource(R.string.common_ai3d_not_video),
            enabled = false)
        Note(stringResource(R.string.settings_ai_on_headset))
    }
    DepthModelCard(model, onDelete = {
        app.library.updateSettings { copy(ai3dPhotos = false, ai3dSlideshows = false) }
    })
    SettingsCard(stringResource(R.string.settings_enhancements)) {
        SettingSwitchRow(stringResource(R.string.settings_smooth_motion), settings.smoothMotion,
            { on -> app.library.updateSettings { copy(smoothMotion = on) } },
            Modifier.testTag("settings-smooth-motion"),
            summary = stringResource(R.string.settings_smooth_motion_summary))
        SettingSwitchRow(stringResource(R.string.settings_ai_hdr), settings.aiHdr && hdrDisplay,
            { on -> app.library.updateSettings { copy(aiHdr = on) } }, Modifier.testTag("settings-ai-hdr"),
            summary = stringResource(if (hdrDisplay) R.string.settings_ai_hdr_summary
                else R.string.settings_ai_hdr_no_display),
            enabled = hdrDisplay)
    }
    AnalysisSettingsSection()

    asking?.let { change ->
        ConfirmDialog(
            title = stringResource(R.string.common_download_model_title),
            message = stringResource(R.string.common_download_model_message,
                (PhotoDepth.MODEL_BYTES / (1024 * 1024)).toString()),
            confirmLabel = stringResource(R.string.common_download),
            onConfirm = {
                asking = null
                set(change, true)
                turnedOn = change
                model.download()
            },
            onDismiss = { asking = null },
        )
    }
}
