package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import kotlinx.coroutines.launch
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/** What the headset is connected to. */
@Composable
internal fun ServersSection(app: AppContext) {
    JellyfinCard(app)
    StashCard(app)
    ReceiveCard(app)
}

@Composable
private fun JellyfinCard(app: AppContext) {
    val auth by app.library.auth.collectAsState()
    val settings by app.library.settings.collectAsState()
    var signingOut by remember { mutableStateOf(false) }
    val saved = app.library.hasSavedAccount()
    val account = when (val state = auth) {
        is AuthState.SignedIn -> state.account
        is AuthState.Unreachable -> state.account
        else -> null
    }
    SettingsCard(stringResource(R.string.settings_jellyfin)) {
        val address = account?.server ?: settings.server
        if (address.isNotEmpty()) Note(address)
        when (val state = auth) {
            is AuthState.SignedIn -> Note(stringResource(R.string.settings_jellyfin_signed_in, state.account.userName))
            is AuthState.Connecting -> Note(stringResource(R.string.settings_jellyfin_connecting, state.server))
            is AuthState.Unreachable -> Problem(stringResource(R.string.settings_jellyfin_unreachable))
            is AuthState.SignedOut -> Note(stringResource(
                if (saved && state.error?.code == "http_401") R.string.settings_jellyfin_expired
                else R.string.settings_jellyfin_signed_out))
        }
        Actions {
            if (auth is AuthState.SignedOut) {
                LabelButton(label = stringResource(R.string.settings_jellyfin_sign_in),
                    modifier = Modifier.testTag("settings-sign-in"), onClick = {
                        // The Library's first page is the sign-in form.
                        app.navigation.popToRoot(Destination.Library)
                        app.navigation.select(Destination.Library)
                    })
            }
            if (auth is AuthState.Unreachable || (auth is AuthState.SignedOut && saved)) {
                LabelButton(label = stringResource(R.string.signin_reconnect), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-reconnect"), onClick = app.library::reconnect)
            }
            if (auth !is AuthState.SignedOut || saved) {
                LabelButton(label = stringResource(R.string.settings_sign_out), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-sign-out"), onClick = { signingOut = true })
            }
        }
    }
    if (signingOut) ConfirmDialog(
        title = stringResource(R.string.settings_sign_out_title),
        message = stringResource(R.string.settings_sign_out_message),
        confirmLabel = stringResource(R.string.settings_sign_out),
        destructive = true,
        onConfirm = {
            signingOut = false
            app.library.signOut()
            app.navigation.popToRoot(Destination.Library)
        },
        onDismiss = { signingOut = false },
    )
}

/** The outcome of asking the Stash server whether it answers. */
private sealed interface StashCheck {
    data object Asking : StashCheck
    data object Answered : StashCheck
    data class Failed(val code: String) : StashCheck
}

@Composable
private fun StashCard(app: AppContext) {
    val stash by app.stash.stash.collectAsState()
    val scope = rememberCoroutineScope()
    var check by remember(stash.server) { mutableStateOf<StashCheck?>(null) }
    var removing by remember { mutableStateOf(false) }
    SettingsCard(stringResource(R.string.settings_stash)) {
        val server = stash.server
        if (server == null) {
            Note(stringResource(R.string.settings_stash_not_set_up))
            Actions {
                LabelButton(label = stringResource(R.string.settings_stash_set_up),
                    modifier = Modifier.testTag("settings-stash"), onClick = { app.navigation.push(Page.StashSetup) })
            }
        } else {
            Note(server)
            when (val result = check) {
                StashCheck.Asking -> Note(stringResource(R.string.settings_stash_checking))
                StashCheck.Answered -> Note(stringResource(R.string.settings_stash_ok),
                    Modifier.testTag("settings-stash-ok"))
                is StashCheck.Failed -> Problem(stashProblemText(result.code), Modifier.testTag("settings-stash-error"))
                null -> Unit
            }
            Actions {
                LabelButton(label = stringResource(R.string.settings_stash_test), style = ButtonStyle.Secondary,
                    enabled = check != StashCheck.Asking, modifier = Modifier.testTag("settings-stash-test"),
                    onClick = {
                        check = StashCheck.Asking
                        scope.launch {
                            val error = app.stash.check()
                            check = if (error == null) StashCheck.Answered else StashCheck.Failed(error.code)
                        }
                    })
                LabelButton(label = stringResource(R.string.settings_stash_change), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-stash"), onClick = { app.navigation.push(Page.StashSetup) })
                LabelButton(label = stringResource(R.string.settings_stash_remove), style = ButtonStyle.Secondary,
                    modifier = Modifier.testTag("settings-stash-remove"), onClick = { removing = true })
            }
        }
    }
    if (removing) ConfirmDialog(
        title = stringResource(R.string.settings_stash_remove_title),
        message = stringResource(R.string.settings_stash_remove_message),
        confirmLabel = stringResource(R.string.settings_stash_remove),
        destructive = true,
        onConfirm = { removing = false; app.stash.remove() },
        onDismiss = { removing = false },
    )
}

@Composable
private fun ReceiveCard(app: AppContext) {
    val auth by app.library.auth.collectAsState()
    val library by app.library.library.collectAsState()
    SettingsCard {
        Note(stringResource(R.string.settings_receive_summary))
        Actions {
            LabelButton(label = stringResource(R.string.signin_receive_settings), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("settings-device-setup"),
                enabled = auth !is AuthState.Connecting && library.preparingItemId == null,
                onClick = { app.navigation.push(Page.DeviceSetup) })
        }
    }
}
