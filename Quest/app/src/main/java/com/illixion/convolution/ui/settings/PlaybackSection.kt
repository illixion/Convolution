package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.PlaybackInfoDisplay
import com.illixion.convolution.data.SegmentSkipping
import com.illixion.convolution.data.StallPolicy
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.SettingChoiceRow
import com.illixion.convolution.ui.components.SettingSwitchRow
import com.illixion.convolution.ui.components.qualityText
import com.illixion.convolution.ui.contracts.AppContext

/** How titles play. */
@Composable
internal fun PlaybackSection(app: AppContext) {
    val settings by app.library.settings.collectAsState()
    SettingsCard {
        SettingChoiceRow(stringResource(R.string.settings_quality),
            StreamQuality.entries.map { it to qualityText(it) }, settings.quality,
            { chosen -> app.library.updateSettings { copy(quality = chosen) } },
            Modifier.testTag("settings-quality"), summary = stringResource(R.string.settings_quality_summary))
        SettingChoiceRow(stringResource(R.string.settings_stall),
            listOf(StallPolicy.LowerAndTell to stringResource(R.string.settings_stall_lower),
                StallPolicy.Ask to stringResource(R.string.settings_stall_ask),
                StallPolicy.Never to stringResource(R.string.settings_stall_never)),
            settings.stallPolicy, { chosen -> app.library.updateSettings { copy(stallPolicy = chosen) } },
            Modifier.testTag("settings-stall"))
        SettingChoiceRow(stringResource(R.string.settings_info),
            listOf(PlaybackInfoDisplay.Always to stringResource(R.string.settings_info_always),
                PlaybackInfoDisplay.WhenOff to stringResource(R.string.settings_info_off),
                PlaybackInfoDisplay.Never to stringResource(R.string.settings_info_never)),
            settings.playbackInfo, { chosen -> app.library.updateSettings { copy(playbackInfo = chosen) } },
            Modifier.testTag("settings-info"))
    }
    SettingsCard {
        SettingChoiceRow(stringResource(R.string.settings_skip),
            listOf(SegmentSkipping.Button to stringResource(R.string.settings_skip_button),
                SegmentSkipping.Automatic to stringResource(R.string.settings_skip_auto)),
            settings.skipSegments, { chosen -> app.library.updateSettings { copy(skipSegments = chosen) } },
            Modifier.testTag("settings-skip"))
        SettingSwitchRow(stringResource(R.string.settings_next), settings.playNextEpisode,
            { on -> app.library.updateSettings { copy(playNextEpisode = on) } },
            Modifier.testTag("settings-next"), summary = stringResource(R.string.settings_next_summary))
        SettingSwitchRow(stringResource(R.string.settings_hide_controls), settings.autoHideControls,
            { on -> app.library.updateSettings { copy(autoHideControls = on) } },
            Modifier.testTag("settings-hide-controls"))
    }
}
