package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.SubtitleSize
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.SettingChoiceRow
import com.illixion.convolution.ui.components.soundFormatName
import com.illixion.convolution.ui.components.soundFormatReasonText
import com.illixion.convolution.ui.components.soundFormatSummary
import com.illixion.convolution.ui.components.soundRows
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.library.detail.languageName

/** Which sound and subtitles a title starts with. */
@Composable
internal fun AudioSection(app: AppContext) {
    val settings by app.library.settings.collectAsState()
    var choosingSound by remember { mutableStateOf(false) }
    SettingsCard {
        ValueRow(stringResource(R.string.common_sound_format), soundFormatName(settings.audioFormat),
            { choosingSound = true }, Modifier.testTag("settings-sound"),
            summary = stringResource(R.string.settings_sound_summary))
        SettingChoiceRow(stringResource(R.string.settings_audio_language),
            listOf("" to stringResource(R.string.settings_audio_language_default)) +
                languageChoices(settings.audioLanguage).map { it to (languageName(it) ?: it) },
            settings.audioLanguage, { chosen -> app.library.updateSettings { copy(audioLanguage = chosen) } },
            Modifier.testTag("settings-audio-language"))
    }
    SettingsCard {
        SettingChoiceRow(stringResource(R.string.settings_subtitle_language),
            listOf("off" to stringResource(R.string.common_subtitles_off),
                "" to stringResource(R.string.settings_subtitle_forced)) +
                languageChoices(settings.subtitleLanguage).map { it to (languageName(it) ?: it) },
            settings.subtitleLanguage, { chosen -> app.library.updateSettings { copy(subtitleLanguage = chosen) } },
            Modifier.testTag("settings-subtitle-language"))
        SettingChoiceRow(stringResource(R.string.settings_subtitle_size),
            listOf(SubtitleSize.Small to stringResource(R.string.settings_size_small),
                SubtitleSize.Medium to stringResource(R.string.settings_size_medium),
                SubtitleSize.Large to stringResource(R.string.settings_size_large)),
            settings.subtitleSize, { chosen -> app.library.updateSettings { copy(subtitleSize = chosen) } },
            Modifier.testTag("settings-subtitle-size"))
    }
    if (choosingSound) {
        val choices = soundRows(settings.audioFormat, emptyList()).map { row ->
            val reason = row.unavailable?.let { soundFormatReasonText(it) }
            Choice(row.format.wire, soundFormatName(row.format), reason ?: soundFormatSummary(row.format),
                enabled = reason == null)
        }
        ChoiceDialog(stringResource(R.string.common_sound_format), choices, settings.audioFormat.wire,
            onSelect = { key ->
                choosingSound = false
                app.library.updateSettings { copy(audioFormat = AudioFormat.of(key)) }
            },
            onDismiss = { choosingSound = false })
    }
}
