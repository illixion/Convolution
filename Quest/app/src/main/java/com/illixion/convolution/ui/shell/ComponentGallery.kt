package com.illixion.convolution.ui.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.illixion.convolution.ui.components.AlbumCard
import com.illixion.convolution.ui.components.Ai3dControl
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.FormField
import com.illixion.convolution.ui.components.LandscapeCard
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.MiniPlayerBar
import com.illixion.convolution.ui.components.OptionRow
import com.illixion.convolution.ui.components.PosterCard
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Scrubber
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.SecureFormField
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.SettingChoiceRow
import com.illixion.convolution.ui.components.SettingSwitchRow
import com.illixion.convolution.ui.components.Shelf
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Ai3dSource
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** Debug builds only: every shared component on one page, so a theme change can be checked at a glance. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun ComponentGalleryRoute(app: AppContext) {
    var segment by remember { mutableIntStateOf(0) }
    var switched by remember { mutableStateOf(true) }
    var choice by remember { mutableStateOf("auto") }
    var dialog by remember { mutableStateOf<String?>(null) }
    var query by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var secret by remember { mutableStateOf("") }
    var position by remember { mutableDoubleStateOf(312.0) }
    var wanted by remember { mutableStateOf(false) }

    ScreenScaffold("Components", tag = "gallery-screen", onBack = { app.navigation.back() }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Column(Modifier.padding(horizontal = Layout.gutter), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                SectionHeader("Buttons")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    LabelButton(label = "Primary", onClick = {})
                    LabelButton(label = "Secondary", style = ButtonStyle.Secondary, onClick = {})
                    LabelButton(label = "Bordered", style = ButtonStyle.Bordered, onClick = {})
                    LabelButton(label = "Borderless", style = ButtonStyle.Borderless, onClick = {})
                    LabelButton(label = "Destructive", style = ButtonStyle.Destructive, onClick = {})
                    LabelButton(label = "Disabled", enabled = false, onClick = {})
                }
                SectionHeader("Choices")
                SegmentedRow(listOf("Movies", "Episodes", "Search"), segment, { segment = it }, tag = "gallery-segment")
                OptionRow("Selected option", true, {}, subtitle = "With a second line")
                OptionRow("Other option", false, {})
                SettingSwitchRow("A switch", switched, { switched = it }, summary = "What it does")
                SettingChoiceRow("A choice", listOf("auto" to "Automatic", "original" to "Original"), choice,
                    { choice = it })
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LabelButton(label = "Confirm dialog", style = ButtonStyle.Secondary, onClick = { dialog = "confirm" },
                        modifier = Modifier.testTag("gallery-confirm"))
                    LabelButton(label = "Choice dialog", style = ButtonStyle.Secondary, onClick = { dialog = "choice" },
                        modifier = Modifier.testTag("gallery-choice"))
                    LabelButton(label = "Side panel", style = ButtonStyle.Secondary, onClick = { dialog = "panel" },
                        modifier = Modifier.testTag("gallery-panel"))
                }
                SectionHeader("Fields")
                SearchField(query, { query = it }, {}, "Search", Modifier.fillMaxWidth())
                FormField(text, { text = it }, "A field", Modifier.widthIn(max = 420.dp))
                SecureFormField(secret, { secret = it }, "A secret", Modifier.widthIn(max = 420.dp))
                SectionHeader("States")
                Spinner()
                ProgressBar(0.4f, Modifier.fillMaxWidth())
                ErrorRow("Something could not be loaded.", "Try again", {})
                Banner("Playing at 4 Mbps because the connection slowed.", actionLabel = "Back to original",
                    onAction = {}, dismissLabel = "Dismiss", onDismiss = {})
                Box(Modifier.fillMaxWidth()) {
                    EmptyState("Nothing here", message = "An empty state with an action.", actionLabel = "Do it")
                }
                LoadingSkeleton(cards = 4)
                SectionHeader("Player")
                Scrubber(position, 5400.0, { position = it })
                Ai3dControl(Ai3dUi(wanted, if (wanted) Ai3dState.Ready(Ai3dSource.OnDevice) else Ai3dState.Available),
                    { wanted = it })
                MiniPlayerBar("A title that is playing", position, 5400.0, true, {}, {})
                Text("Display", style = UiSetTheme.typography.display)
                Text("Headline", style = UiSetTheme.typography.headline)
                Text("Title", style = UiSetTheme.typography.title)
                Text("Label", style = UiSetTheme.typography.label)
                Text("Body", style = UiSetTheme.typography.body)
                Text("Caption", style = UiSetTheme.typography.caption,
                    color = UiSetTheme.colorScheme.surface.content.secondary)
            }
            Shelf("Posters") {
                items(3) { index ->
                    PosterCard("Title ${index + 1}", {}, subtitle = "2024", progress = if (index == 0) 0.4f else null,
                        badges = if (index == 1) listOf("4K", "DV") else emptyList(), watched = index == 2) {
                        Box(Modifier.fillMaxSize().background(UiSetTheme.colorScheme.accent.content.primary.copy(alpha = 0.2f)))
                    }
                }
            }
            Shelf("Landscape") {
                items(2) { index ->
                    LandscapeCard("Episode ${index + 1}", {}, subtitle = "S1", downloaded = index == 1) {
                        Box(Modifier.fillMaxSize())
                    }
                }
            }
            Shelf("Albums") {
                items(2) { index ->
                    AlbumCard("Album ${index + 1}", {}, subtitle = "12 pictures") { Box(Modifier.fillMaxSize()) }
                }
            }
        }
    }
    when (dialog) {
        "confirm" -> ConfirmDialog("Remove download?", "The file is deleted from this headset.", "Remove",
            onConfirm = { dialog = null }, onDismiss = { dialog = null }, destructive = true)
        "choice" -> ChoiceDialog("Quality", listOf(Choice("auto", "Automatic"), Choice("original", "Original"),
            Choice("4", "4 Mbps", "Converted on the server")), choice, { choice = it; dialog = null }, { dialog = null })
        "panel" -> SidePanel("gallery", "Adjustments", { dialog = null }) {
            SettingSwitchRow("A switch", switched, { switched = it })
        }
    }
}
