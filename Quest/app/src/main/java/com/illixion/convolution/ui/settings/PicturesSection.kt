package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.GridLayout
import com.illixion.convolution.ui.components.SettingChoiceRow
import com.illixion.convolution.ui.components.SettingSwitchRow
import com.illixion.convolution.ui.contracts.AppContext

/** How pictures are laid out and shown. */
@Composable
internal fun PicturesSection(app: AppContext) {
    val settings by app.library.settings.collectAsState()
    SettingsCard {
        SettingChoiceRow(stringResource(R.string.settings_grid),
            listOf(GridLayout.Square to stringResource(R.string.settings_grid_square),
                GridLayout.Original to stringResource(R.string.settings_grid_original)),
            settings.gridLayout, { chosen -> app.library.updateSettings { copy(gridLayout = chosen) } },
            Modifier.testTag("settings-grid"))
        SettingSwitchRow(stringResource(R.string.settings_titles), settings.thumbnailTitles,
            { on -> app.library.updateSettings { copy(thumbnailTitles = on) } },
            Modifier.testTag("settings-thumbnail-titles"))
        SettingChoiceRow(stringResource(R.string.settings_slideshow),
            intervalChoices(settings.slideshowSeconds).map {
                it to stringResource(R.string.settings_seconds, it.toString())
            },
            settings.slideshowSeconds, { chosen -> app.library.updateSettings { copy(slideshowSeconds = chosen) } },
            Modifier.testTag("settings-slideshow"))
    }
}
