package com.illixion.convolution

import androidx.compose.ui.res.stringResource
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Settings → Analysis computer: pair with a Vergence coordinator (the desktop
 * app or the home server's `vergenced`) by its six-digit code, or paste its
 * address and a token as the Vision Pro's Analysis Server section takes
 * them. Smooth Motion for 3D titles reads the fields it prepares.
 */
@Composable
fun AnalysisSettingsSection() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var summary by remember { mutableStateOf(AnalysisSettings.summary(context)) }
    var smooth by remember { mutableStateOf(AnalysisSettings.smoothMotion(context)) }
    var hdr by remember { mutableStateOf(AnalysisSettings.aiHdr(context)) }
    val hdrDisplay = remember { AnalysisSettings.displayIsHdr(context) }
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
        code = null; message = context.getString(R.string.connecting)
        client.pair(host, port, AnalysisSettings.deviceId(context), "Quest (${Build.MODEL})", object : CoordinatorPairingClient.Listener {
            override fun onCode(code6: String, hostName: String) {
                code = "${code6.take(3)} ${code6.drop(3)}" to hostName
                message = context.getString(R.string.check_code_and_pair, hostName)
            }
            override fun onPaired(result: CoordinatorPairingClient.Result) {
                val host = result.addresses.first()
                AnalysisSettings.savePaired(context, host, result.hostId, result.hostName, result.addresses, result.token)
                code = null; summary = AnalysisSettings.summary(context); address = host
                message = context.getString(R.string.paired_with_host, result.hostName)
            }
            override fun onFailed(text: String) { code = null; message = text }
        })
    }

    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Color(0xFF30303A)).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(stringResource(R.string.analysis_computer), style = MaterialTheme.typography.titleMedium)
        Text(summary ?: stringResource(R.string.pair_with_the_vergence_app_on_a_mac_or_pc_or_a_vergence_se),
            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(R.string.smooth_motion), style = MaterialTheme.typography.bodyLarge)
                Text(stringResource(R.string.in_between_frames_for_3d_and_2d_titles_from_the_analysis_c),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Switch(checked = smooth, onCheckedChange = { smooth = it; AnalysisSettings.setSmoothMotion(context, it) })
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(stringResource(R.string.ai_hdr_for_2d_titles), style = MaterialTheme.typography.bodyLarge)
                Text(if (hdrDisplay) stringResource(R.string.highlights_from_the_analysis_computer_s_gain_grids_held_be)
                     else stringResource(R.string.this_headset_s_display_isn_t_hdr_so_2d_titles_play_as_they),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Switch(checked = hdr && hdrDisplay, enabled = hdrDisplay, onCheckedChange = { hdr = it; AnalysisSettings.setAiHdr(context, it) })
        }
        code?.let { (digits, host) ->
            Text(digits, fontFamily = FontFamily.Monospace, fontSize = 40.sp, color = Color.White)
            Text(stringResource(R.string.same_pairing_code, host), style = MaterialTheme.typography.bodyMedium)
            OutlinedButton(onClick = { client.cancel() }) { Text(stringResource(R.string.cancel)) }
        }
        if (code == null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = {
                    if (searching) { discovery.stop(); searching = false } else { found = emptyList(); discovery.start(); searching = true }
                }) { Text(if (searching) stringResource(R.string.stop_looking) else stringResource(R.string.find_computers)) }
                OutlinedButton(onClick = { manual = !manual }) { Text(if (manual) stringResource(R.string.hide_address) else stringResource(R.string.enter_address)) }
            }
            if (searching && found.isEmpty()) Text(stringResource(R.string.open_vergence_on_your_computer_and_choose_pair_a_headset),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            found.forEach { computer ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(if (computer.pairing) computer.name else stringResource(R.string.host_not_pairing, computer.name), Modifier.weight(1f))
                    TextButton(onClick = { pair(computer.host, computer.port) }) { Text(stringResource(R.string.pair)) }
                }
            }
            if (manual) {
                Text(stringResource(R.string.pair_by_address_the_computer_s_address_vergence_shows_it_w),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedTextField(link, { link = it }, label = { Text(stringResource(R.string.pair_address_example)) }, singleLine = true)
                TextButton(onClick = {
                    val target = pairTarget(link)
                    if (target == null) message = context.getString(R.string.enter_the_computer_s_address_or_its_vergence_pair_link)
                    else pair(target.first, target.second)
                }) { Text(stringResource(R.string.pair)) }
                Text(stringResource(R.string.or_a_vergence_server_s_http_address_and_a_play_token), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                OutlinedTextField(address, { address = it }, singleLine = true,
                    label = { Text(if (AnalysisSettings.isPaired(context)) stringResource(R.string.paired_computer_s_address) else stringResource(R.string.server_http_host_8420)) })
                OutlinedTextField(token, { token = it }, label = { Text(stringResource(R.string.token)) }, singleLine = true,
                    visualTransformation = PasswordVisualTransformation())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = {
                        val base = coordinatorBaseUrl(address, AnalysisSettings.DEFAULT_HTTP_PORT)
                        when {
                            token.isBlank() && AnalysisSettings.isPaired(context) && address.isNotBlank() -> {
                                AnalysisSettings.setPairedHost(context, address.trim()); summary = AnalysisSettings.summary(context); message = context.getString(R.string.address_saved)
                            }
                            base == null -> message = context.getString(R.string.enter_the_server_s_address)
                            token.isBlank() -> message = context.getString(R.string.enter_the_token_vergenced_token_add_name_grants_play_print)
                            else -> {
                                AnalysisSettings.saveManual(context, base, token.trim()); token = ""
                                summary = AnalysisSettings.summary(context); message = context.getString(R.string.saved)
                            }
                        }
                    }) { Text(stringResource(R.string.save)) }
                    TextButton(onClick = {
                        message = context.getString(R.string.checking)
                        scope.launch {
                            message = withContext(Dispatchers.IO) {
                                val config = AnalysisSettings.current(context) ?: return@withContext context.getString(R.string.no_analysis_computer_is_set)
                                val client = CoordinatorClient(config)
                                try {
                                    if (client.healthy()) context.getString(R.string.the_analysis_computer_answers) else context.getString(R.string.it_answered_but_not_as_a_vergence_server)
                                } catch (e: Exception) { context.getString(R.string.analysis_connection_failed, e.javaClass.simpleName) } finally { client.close() }
                            }
                        }
                    }) { Text(stringResource(R.string.test)) }
                }
            }
            if (summary != null) TextButton(onClick = { AnalysisSettings.forget(context); summary = null; message = context.getString(R.string.forgotten_remove_this_quest_from_vergence_s_devices_list_t) }) {
                Text(stringResource(R.string.forget_this_computer))
            }
        }
        if (message.isNotEmpty()) Text(message, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
