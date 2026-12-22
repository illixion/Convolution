package com.illixion.convolution.ui.signin

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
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
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.R
import com.illixion.convolution.data.Action
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.CoreError
import com.illixion.convolution.data.Notice
import com.illixion.convolution.ui.components.FormField
import com.illixion.convolution.ui.components.ProgressBar
import com.illixion.convolution.ui.components.SecureFormField
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/** A localhost server in debug builds, so a development run isn't typing an address. */
private val DEFAULT_SERVER = if (BuildConfig.DEBUG) "http://127.0.0.1:8097" else ""

/** The Library destination before there is an account. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SignInRoute(app: AppContext) {
    val auth by app.library.auth.collectAsState()
    val notice by app.library.notice.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    var server by rememberSaveable { mutableStateOf(app.library.settings.value.server.ifEmpty { DEFAULT_SERVER }) }
    var username by rememberSaveable { mutableStateOf(app.library.settings.value.userName) }
    // Never saved: the password stays in memory only.
    var password by remember { mutableStateOf("") }
    // Which attempt's failure is showing: typing again puts it away.
    var attempted by rememberSaveable { mutableStateOf(false) }
    val busy = auth is AuthState.Connecting
    val ready = canSignIn(server, username, busy)
    val submit = {
        if (ready) {
            attempted = true
            val secret = password
            password = ""
            app.library.signIn(server, username, secret, remember = true)
        }
    }
    val failed = (notice as? Notice.Failed)?.takeIf { it.action == Action.SignIn }?.error
    val expired = (auth as? AuthState.SignedOut)?.error
    val problem = when {
        busy -> null
        failed != null -> signInProblemText(failed)
        // A saved sign-in that was refused, not a password just typed.
        !attempted && expired?.code == "http_401" -> stringResource(R.string.signin_error_expired)
        expired != null -> signInProblemText(expired)
        else -> null
    }

    BoxWithConstraints(Modifier.fillMaxSize().testTag("signin-screen")) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).heightIn(min = maxHeight)
            .padding(Layout.gutter), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center) {
            Surface(Modifier.widthIn(max = 420.dp).fillMaxWidth(), colors = panelColors(),
                shape = RoundedCornerShape(24.dp)) {
                Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(stringResource(R.string.signin_title), style = UiSetTheme.typography.title)
                    FormField(server, { server = it; attempted = false }, stringResource(R.string.signin_server),
                        keyboardType = KeyboardType.Uri, tag = "signin-server")
                    FormField(username, { username = it; attempted = false }, stringResource(R.string.signin_username),
                        tag = "signin-username")
                    SecureFormField(password, { password = it; attempted = false },
                        stringResource(R.string.signin_password), onSubmit = submit, tag = "signin-password")
                    LabelButton(label = stringResource(R.string.signin_button), enabled = ready, onClick = submit,
                        modifier = Modifier.fillMaxWidth().heightIn(min = Layout.primaryTarget)
                            .testTag("signin-button"))
                    if (busy) {
                        ProgressBar(null, Modifier.fillMaxWidth())
                        Text(stringResource(R.string.signin_connecting), style = UiSetTheme.typography.bodySmall)
                    }
                    problem?.let {
                        Text(it, style = UiSetTheme.typography.bodySmall,
                            color = UiSetTheme.colorScheme.negative.content, modifier = Modifier.testTag("signin-error"))
                    }
                    FlowRow(Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                        verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        LabelButton(label = stringResource(R.string.signin_receive_settings), enabled = !busy,
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("signin-setup"),
                            onClick = { app.navigation.push(Page.DeviceSetup) })
                        if (!busy && app.library.hasSavedAccount()) LabelButton(
                            label = stringResource(R.string.signin_reconnect), style = ButtonStyle.Secondary,
                            modifier = Modifier.testTag("signin-reconnect"), onClick = app.library::reconnect)
                        if (downloads.isNotEmpty()) LabelButton(label = stringResource(R.string.signin_on_device),
                            style = ButtonStyle.Secondary, modifier = Modifier.testTag("signin-downloads"),
                            onClick = { app.navigation.select(Destination.OnDevice) })
                    }
                }
            }
        }
    }
}

@Composable
private fun signInProblemText(error: CoreError): String = when (signInProblem(error.code)) {
    SignInProblem.Unreachable -> stringResource(R.string.signin_error_unreachable)
    SignInProblem.Refused -> stringResource(R.string.signin_error_refused)
    SignInProblem.BadAddress -> stringResource(R.string.signin_error_address)
    SignInProblem.ServerError -> stringResource(R.string.signin_error_server, error.code.removePrefix("http_"))
    SignInProblem.Other -> stringResource(R.string.signin_error_other)
}
