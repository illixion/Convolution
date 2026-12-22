package com.illixion.convolution.ui.signin

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.illixion.convolution.R
import com.illixion.convolution.SetupStore
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.receiveSetup
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.opaqueBase
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme
import org.json.JSONObject

/** Where receiving settings has got to. */
private enum class Setup { Starting, Waiting, Received, Expired, Failed }

/** Shows a QR code and receives Stash or Jellyfin settings from another device. */
@Composable
fun DeviceSetupRoute(app: AppContext) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val importPayload by rememberUpdatedState<(JSONObject) -> String>({ payload -> importSetup(app, SetupStore(context), payload) })
    var retry by remember { mutableIntStateOf(0) }
    var code by remember { mutableStateOf<Bitmap?>(null) }
    var status by remember { mutableStateOf(Setup.Starting) }

    LaunchedEffect(retry, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            if (status == Setup.Received) return@repeatOnLifecycle
            code = null
            status = Setup.Starting
            try {
                receiveSetup(context, onCode = { code = it; status = Setup.Waiting },
                    onImport = { importPayload(it) })
                status = Setup.Received
            } catch (_: TimeoutCancellationException) {
                status = Setup.Expired
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                status = Setup.Failed
            } finally {
                code = null
            }
        }
    }

    // It covers the window, so it brings its own background.
    ScreenScaffold(stringResource(R.string.signin_setup_title), modifier = Modifier.opaqueBase(),
        tag = "device-setup-screen", onBack = { app.navigation.back() }) {
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Layout.gutter,
            vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            val qr = code
            if (qr != null) {
                Image(qr.asImageBitmap(), contentDescription = stringResource(R.string.signin_setup_qr),
                    modifier = Modifier.size(300.dp))
                Text(stringResource(R.string.signin_setup_scan), style = UiSetTheme.typography.body,
                    textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 420.dp))
            }
            when (status) {
                Setup.Starting -> {
                    Spinner()
                    Text(stringResource(R.string.signin_setup_starting))
                }
                Setup.Waiting -> Text(stringResource(R.string.signin_setup_waiting),
                    modifier = Modifier.testTag("setup-waiting"))
                Setup.Received -> Text(stringResource(R.string.signin_setup_received),
                    modifier = Modifier.testTag("setup-received"))
                Setup.Expired -> Text(stringResource(R.string.signin_setup_expired),
                    modifier = Modifier.testTag("setup-expired"))
                Setup.Failed -> Text(stringResource(R.string.signin_setup_failed),
                    modifier = Modifier.testTag("setup-failed"))
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (status == Setup.Received) LabelButton(label = stringResource(R.string.signin_setup_done),
                    onClick = { app.navigation.back() }, modifier = Modifier.testTag("setup-done"))
                if (status == Setup.Expired || status == Setup.Failed) LabelButton(
                    label = stringResource(R.string.signin_setup_new_code), onClick = { retry++ })
            }
        }
    }
}

/** Empty when accepted; otherwise the reason, which the sending device shows. */
private fun importSetup(app: AppContext, store: SetupStore, payload: JSONObject): String {
    if (app.library.auth.value is AuthState.Connecting || app.library.library.value.preparingItemId != null) {
        return "Wait for Convolution to finish its current action, then send again."
    }
    val (hasStash, hasJellyfin) = store.import(payload)
    if (hasStash) app.stash.refresh()
    if (hasJellyfin) app.library.accountReplaced()
    return ""
}
