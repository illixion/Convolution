package com.illixion.convolution.ui.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.Catalog
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** Settings: what the app does, and what it is connected to. */
@Composable
fun SettingsRoute(app: AppContext) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val stash by app.stash.stash.collectAsState()
    ScreenScaffold(stringResource(R.string.settings_title), tag = "settings-screen") {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Layout.gutter)
            .padding(bottom = 24.dp).widthIn(max = 720.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(stringResource(R.string.settings_playback), stringResource(R.string.settings_playback_summary))
            Row(stringResource(R.string.settings_presentation), stringResource(R.string.settings_presentation_summary))
            val titles = state.catalog(Catalog.Movies).total
            if (titles > 0) Row(stringResource(R.string.settings_library_row),
                stringResource(R.string.settings_title_count, titles.toString()))
            val server = stash.server
            if (server != null) Row(stringResource(R.string.settings_stash_title),
                stringResource(R.string.settings_stash_connected, server),
                Modifier.testTag("settings-stash").clip(RowShape).clickable { app.navigation.push(Page.StashSetup) })
            else LabelButton(label = stringResource(R.string.settings_stash_title),
                modifier = Modifier.testTag("settings-stash"), style = ButtonStyle.Secondary,
                onClick = { app.navigation.push(Page.StashSetup) })
            LabelButton(label = stringResource(R.string.settings_device_setup), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("settings-device-setup"),
                enabled = auth !is AuthState.Connecting && state.preparingItemId == null,
                onClick = { app.navigation.push(Page.DeviceSetup) })
            AnalysisSettingsSection()
            if (auth !is AuthState.SignedOut || app.library.hasSavedAccount()) {
                LabelButton(label = stringResource(R.string.settings_sign_out), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-sign-out"), onClick = {
                        app.library.signOut()
                        app.navigation.popToRoot(Destination.Library)
                    })
            }
            if (BuildConfig.DEBUG) {
                LabelButton(label = stringResource(R.string.shell_gallery), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-gallery"),
                    onClick = { app.navigation.push(Page.ComponentGallery) })
            }
        }
    }
}

/** One section on its own page, where the window is too narrow for the list beside it. */
@Composable
fun SettingsSectionRoute(app: AppContext, section: String) = SettingsRoute(app)

private val RowShape = RoundedCornerShape(16.dp)

@Composable
private fun Row(title: String, summary: String, modifier: Modifier = Modifier) {
    Surface(modifier.fillMaxWidth(), colors = panelColors(), shape = RowShape) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(title, style = UiSetTheme.typography.label)
            Text(summary, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.surface.content.secondary)
        }
    }
}
