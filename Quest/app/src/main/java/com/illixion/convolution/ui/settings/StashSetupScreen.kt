package com.illixion.convolution.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.FormField
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SecureFormField
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/** A Stash server's address and key, saved only once the server has answered. */
@Composable
fun StashSetupRoute(app: AppContext) {
    val state by app.stash.stash.collectAsState()
    var server by rememberSaveable { mutableStateOf(state.server.orEmpty()) }
    // Never saved: the key stays in memory only.
    var key by remember { mutableStateOf("") }
    var submitted by rememberSaveable { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    val ready = server.isNotBlank() && !state.connecting
    val connect = {
        if (ready) {
            submitted = true
            app.stash.connect(server, key)
        }
    }
    LaunchedEffect(submitted, state.connecting, state.connectError, state.server) {
        if (submitted && !state.connecting && state.connectError == null && state.server != null) {
            submitted = false
            app.navigation.back()
        }
    }
    ScreenScaffold(stringResource(R.string.settings_stash_title), tag = "stash-setup-screen",
        onBack = { app.navigation.back() }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Layout.gutter,
            vertical = 8.dp).widthIn(max = 560.dp).align(Alignment.TopCenter),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            state.server?.let { Note(stringResource(R.string.settings_stash_connected, it)) }
            FormField(server, { server = it }, stringResource(R.string.settings_stash_url),
                keyboardType = KeyboardType.Uri, supportingText = stringResource(R.string.settings_stash_url_example),
                tag = "stash-server")
            SecureFormField(key, { key = it }, stringResource(R.string.settings_stash_key), onSubmit = connect,
                tag = "stash-key")
            state.connectError?.let { Problem(stashProblemText(it.code), Modifier.testTag("stash-error")) }
            if (state.connecting) {
                ProgressBar(null, Modifier.fillMaxWidth())
                Note(stringResource(R.string.settings_stash_checking))
            }
            Actions {
                LabelButton(label = stringResource(R.string.settings_stash_test_save), enabled = ready,
                    modifier = Modifier.testTag("stash-connect"), onClick = connect)
                LabelButton(label = stringResource(R.string.signin_receive_settings), style = ButtonStyle.Secondary,
                    onClick = { app.navigation.push(Page.DeviceSetup) })
                if (state.server != null) LabelButton(label = stringResource(R.string.settings_stash_remove),
                    style = ButtonStyle.Secondary, modifier = Modifier.testTag("stash-remove"),
                    onClick = { removing = true })
            }
        }
    }
    if (removing) ConfirmDialog(
        title = stringResource(R.string.settings_stash_remove_title),
        message = stringResource(R.string.settings_stash_remove_message),
        confirmLabel = stringResource(R.string.settings_stash_remove),
        destructive = true,
        onConfirm = {
            removing = false
            app.stash.remove()
            app.navigation.back()
        },
        onDismiss = { removing = false },
    )
}
