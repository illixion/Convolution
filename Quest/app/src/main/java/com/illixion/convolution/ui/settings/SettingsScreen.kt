package com.illixion.convolution.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** Settings: the section list beside the section where there is room for both. */
@Composable
fun SettingsRoute(app: AppContext) {
    var selected by rememberSaveable { mutableStateOf(SettingsSection.Servers) }
    ScreenScaffold(stringResource(R.string.settings_title), tag = "settings-screen") {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            if (maxWidth >= TWO_PANE_WIDTH_DP.dp) {
                Row(Modifier.fillMaxSize()) {
                    SectionList(selected, { selected = it }, Modifier.width(240.dp).fillMaxHeight())
                    SectionContent(app, selected, Modifier.weight(1f).fillMaxHeight())
                }
            } else {
                SectionList(null, { app.navigation.push(Page.SettingsSection(it.key)) }, Modifier.fillMaxSize())
            }
        }
    }
}

/** One section on its own page, where the window is too narrow for the list beside it. */
@Composable
fun SettingsSectionRoute(app: AppContext, section: String) {
    val found = SettingsSection.of(section) ?: SettingsSection.Servers
    ScreenScaffold(sectionTitle(found), tag = "settings-section-screen", onBack = { app.navigation.back() }) {
        SectionContent(app, found, Modifier.fillMaxSize())
    }
}

@Composable
private fun sectionTitle(section: SettingsSection): String = stringResource(when (section) {
    SettingsSection.Servers -> R.string.settings_section_servers
    SettingsSection.Playback -> R.string.settings_section_playback
    SettingsSection.Audio -> R.string.settings_section_audio
    SettingsSection.Ai -> R.string.settings_section_ai
    SettingsSection.Pictures -> R.string.settings_section_pictures
    SettingsSection.Storage -> R.string.settings_section_storage
    SettingsSection.About -> R.string.settings_section_about
})

@Composable
private fun sectionIcon(section: SettingsSection): ImageVector = when (section) {
    SettingsSection.Servers -> Icons.Regular.Computer
    SettingsSection.Playback -> Icons.Regular.Play
    SettingsSection.Audio -> Icons.Regular.ClosedCaptioning
    SettingsSection.Ai -> Icons.Regular.MediaImmersivePhoto
    SettingsSection.Pictures -> Icons.Regular.Image
    SettingsSection.Storage -> Icons.Regular.Storage
    SettingsSection.About -> Icons.Regular.Info
}

/** [selected] is null where choosing a section opens a page of its own. */
@Composable
private fun SectionList(selected: SettingsSection?, onSelect: (SettingsSection) -> Unit, modifier: Modifier) {
    Column(modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        SettingsSection.entries.forEach { section ->
            val chosen = section == selected
            val colors = if (chosen) UiSetTheme.colorScheme.selected else UiSetTheme.colorScheme.surface
            Row(Modifier.fillMaxWidth().testTag("settings-section-${section.key}").clip(RoundedCornerShape(16.dp))
                .background(colors.container.brush)
                .selectable(selected = chosen, role = Role.Tab, onClick = { onSelect(section) })
                .heightIn(min = Layout.minTarget).padding(horizontal = 16.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(sectionIcon(section), contentDescription = null, tint = colors.content.primary)
                Text(sectionTitle(section), Modifier.weight(1f), style = UiSetTheme.typography.label,
                    color = colors.content.primary)
                if (selected == null) Icon(Icons.Regular.ChevronRight, contentDescription = null,
                    tint = colors.content.secondary)
            }
        }
    }
}

@Composable
private fun SectionContent(app: AppContext, section: SettingsSection, modifier: Modifier) {
    // Another section starts at its top.
    key(section) {
        Column(modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 8.dp)
            .widthIn(max = 640.dp).testTag("settings-${section.key}"),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            when (section) {
                SettingsSection.Servers -> ServersSection(app)
                SettingsSection.Playback -> PlaybackSection(app)
                SettingsSection.Audio -> AudioSection(app)
                SettingsSection.Ai -> AiSection(app)
                SettingsSection.Pictures -> PicturesSection(app)
                SettingsSection.Storage -> StorageSection(app)
                SettingsSection.About -> AboutSection(app)
            }
        }
    }
}
