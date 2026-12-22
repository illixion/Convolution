package com.illixion.convolution.ui.settings

import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.illixion.convolution.AnalysisSettings
import com.illixion.convolution.CoordinatorClient
import com.illixion.convolution.CoordinatorDiscovery
import com.illixion.convolution.CoordinatorPairingClient
import com.illixion.convolution.R
import com.illixion.convolution.coordinatorBaseUrl
import com.illixion.convolution.pairTarget
import com.illixion.convolution.ui.components.FormField
import com.illixion.convolution.ui.components.SecureFormField
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.theme.UiSetTheme

/**
 * The analysis computer card of the AI features section: pair with a Vergence coordinator (the desktop
 * app or the home server's `vergenced`) by its six-digit code, or paste its
 * address and a token as the Vision Pro's Analysis Server section takes
 * them. Smooth Motion for 3D titles reads the fields it prepares.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun AnalysisSettingsSection() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var summary by remember { mutableStateOf(AnalysisSettings.summary(context)) }
    var found by remember { mutableStateOf<List<CoordinatorDiscovery.Found>>(emptyList()) }
    var searching by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf<Pair<String, String>?>(null) }
    var message by remember { mutableStateOf("") }
    var manual by remember { mutableStateOf(false) }
    var address by remember { mutableStateOf(AnalysisSettings.address(context)) }
    var token by remember { mutableStateOf("") }
    var link by remember { mutableStateOf("") }
    val client = remember { CoordinatorPairingClient() }
    val discovery = remember { CoordinatorDiscovery(context) { found = it } }
    DisposableEffect(Unit) { onDispose { discovery.stop(); client.cancel() } }

    fun pair(host: String, port: Int) {
        code = null; message = context.getString(R.string.settings_analysis_connecting)
        client.pair(host, port, AnalysisSettings.deviceId(context), "Quest (${Build.MODEL})", object : CoordinatorPairingClient.Listener {
            override fun onCode(code6: String, hostName: String) {
                code = "${code6.take(3)} ${code6.drop(3)}" to hostName
                message = context.getString(R.string.settings_analysis_check_code, hostName)
            }
            override fun onPaired(result: CoordinatorPairingClient.Result) {
                val host = result.addresses.first()
                AnalysisSettings.savePaired(context, host, result.hostId, result.hostName, result.addresses, result.token)
                code = null; summary = AnalysisSettings.summary(context); address = host
                message = context.getString(R.string.settings_analysis_paired, result.hostName)
            }
            override fun onFailed(text: String) { code = null; message = text }
        })
    }

    val secondary = UiSetTheme.colorScheme.surface.content.secondary
    SettingsCard(stringResource(R.string.settings_analysis_title), Modifier.testTag("settings-analysis")) {
        Note(summary ?: stringResource(R.string.settings_analysis_intro))
        code?.let { (digits, host) ->
            Text(digits, style = UiSetTheme.typography.display.copy(fontFamily = FontFamily.Monospace))
            Text(stringResource(R.string.settings_analysis_same_code, host), style = UiSetTheme.typography.bodySmall)
            LabelButton(label = stringResource(R.string.common_cancel), style = ButtonStyle.Secondary,
                onClick = { client.cancel() })
        }
        if (code == null) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LabelButton(label = stringResource(if (searching) R.string.settings_analysis_stop else R.string.settings_analysis_find),
                    onClick = {
                        if (searching) { discovery.stop(); searching = false } else { found = emptyList(); discovery.start(); searching = true }
                    })
                LabelButton(label = stringResource(if (manual) R.string.settings_analysis_hide_address else R.string.settings_analysis_enter_address),
                    style = ButtonStyle.Secondary, onClick = { manual = !manual })
            }
            if (searching && found.isEmpty()) Text(stringResource(R.string.settings_analysis_open_vergence),
                style = UiSetTheme.typography.bodySmall, color = secondary)
            found.forEach { computer ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(if (computer.pairing) computer.name else stringResource(R.string.settings_analysis_not_pairing, computer.name), Modifier.weight(1f))
                    LabelButton(label = stringResource(R.string.settings_analysis_pair), style = ButtonStyle.Secondary,
                        onClick = { pair(computer.host, computer.port) })
                }
            }
            if (manual) {
                Text(stringResource(R.string.settings_analysis_by_address),
                    style = UiSetTheme.typography.bodySmall, color = secondary)
                FormField(link, { link = it }, stringResource(R.string.settings_analysis_address_example))
                LabelButton(label = stringResource(R.string.settings_analysis_pair), style = ButtonStyle.Secondary, onClick = {
                    val target = pairTarget(link)
                    if (target == null) message = context.getString(R.string.settings_analysis_enter_link)
                    else pair(target.first, target.second)
                })
                Text(stringResource(R.string.settings_analysis_or_server), style = UiSetTheme.typography.bodySmall,
                    color = secondary)
                FormField(address, { address = it }, stringResource(
                    if (AnalysisSettings.isPaired(context)) R.string.settings_analysis_paired_address else R.string.settings_analysis_server_hint),
                    keyboardType = KeyboardType.Uri)
                SecureFormField(token, { token = it }, stringResource(R.string.settings_analysis_token))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LabelButton(label = stringResource(R.string.settings_analysis_save), onClick = {
                        val base = coordinatorBaseUrl(address, AnalysisSettings.DEFAULT_HTTP_PORT)
                        when {
                            token.isBlank() && AnalysisSettings.isPaired(context) && address.isNotBlank() -> {
                                AnalysisSettings.setPairedHost(context, address.trim()); summary = AnalysisSettings.summary(context); message = context.getString(R.string.settings_analysis_address_saved)
                            }
                            base == null -> message = context.getString(R.string.settings_analysis_enter_server)
                            token.isBlank() -> message = context.getString(R.string.settings_analysis_enter_token)
                            else -> {
                                AnalysisSettings.saveManual(context, base, token.trim()); token = ""
                                summary = AnalysisSettings.summary(context); message = context.getString(R.string.settings_analysis_saved)
                            }
                        }
                    })
                    LabelButton(label = stringResource(R.string.settings_analysis_test), style = ButtonStyle.Secondary, onClick = {
                        message = context.getString(R.string.settings_analysis_checking)
                        scope.launch {
                            message = withContext(Dispatchers.IO) {
                                val config = AnalysisSettings.current(context) ?: return@withContext context.getString(R.string.settings_analysis_none)
                                val client = CoordinatorClient(config)
                                try {
                                    if (client.healthy()) context.getString(R.string.settings_analysis_answers) else context.getString(R.string.settings_analysis_not_vergence)
                                } catch (e: Exception) { context.getString(R.string.settings_analysis_failed, e.javaClass.simpleName) } finally { client.close() }
                            }
                        }
                    })
                }
            }
            if (summary != null) LabelButton(label = stringResource(R.string.settings_analysis_forget),
                style = ButtonStyle.Destructive, onClick = {
                    AnalysisSettings.forget(context); summary = null
                    message = context.getString(R.string.settings_analysis_forgotten)
                })
        }
        if (message.isNotEmpty()) Text(message, style = UiSetTheme.typography.bodySmall, color = secondary)
    }
}
