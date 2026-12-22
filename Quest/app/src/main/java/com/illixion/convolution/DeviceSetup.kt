package com.illixion.convolution

import androidx.compose.ui.res.stringResource
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import org.bouncycastle.crypto.hpke.HPKE
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URI
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal data class StashConnection(val server: String, val key: String)
internal data class JellyfinConnection(val server: String, val userId: String, val token: String)

internal class SetupStore(context: Context) {
    private val secure = SecureStore(context, "device-setup")
    private fun settings() = secure.get("servers")?.let(::JSONObject) ?: JSONObject()

    fun stash(): StashConnection? = settings().optJSONObject("stash")?.let {
        StashConnection(it.getString("url"), it.getString("apiKey"))
    }

    fun jellyfin(): JellyfinConnection? = settings().optJSONObject("jellyfin")?.let {
        JellyfinConnection(it.getString("server"), it.getString("userId"), it.getString("accessToken"))
    }

    fun saveStash(stash: StashConnection) {
        val settings = settings().put("stash", JSONObject().put("url", stash.server).put("apiKey", stash.key))
        secure.put("servers", settings.toString())
    }

    fun saveJellyfin(connection: JellyfinConnection) {
        val settings = settings().put("jellyfin", JSONObject().put("server", connection.server)
            .put("userId", connection.userId).put("accessToken", connection.token))
        secure.put("servers", settings.toString())
    }

    fun forgetStash() {
        val settings = settings()
        settings.remove("stash")
        secure.put("servers", if (settings.length() == 0) null else settings.toString())
    }

    fun forgetJellyfin() {
        val settings = settings()
        settings.remove("jellyfin")
        secure.put("servers", if (settings.length() == 0) null else settings.toString())
    }

    /** Store only supported entries. A failed import leaves the current set intact. */
    fun import(payload: JSONObject): Pair<Boolean, Boolean> {
        require(payload.getInt("version") == 1)
        val settings = settings()
        val stash = payload.optJSONObject("stash")
        val jellyfin = payload.optJSONObject("jellyfin")
        val session = jellyfin?.optJSONObject("session")
        if (payload.optJSONObject("nextcloud") != null || (jellyfin != null && session == null)) {
            throw UnsupportedSetupSource()
        }
        require(stash != null || session != null)
        if (stash != null) {
            settings.put("stash", JSONObject().put("url", serverURL(stash.getString("url")))
                .put("apiKey", stash.getString("apiKey").also { require(it.none(Char::isISOControl)) }))
        }
        if (jellyfin != null && session != null) {
            val id = session.getString("userId")
            require(id.isNotBlank() && id.all { it.isLetterOrDigit() || it == '-' })
            val token = session.getString("accessToken")
            require(token.isNotBlank() && token.none { it.isISOControl() || it == '"' || it == '\\' })
            settings.put("jellyfin", JSONObject().put("server", serverURL(jellyfin.getString("server")))
                .put("userId", id).put("accessToken", token))
        }
        secure.put("servers", settings.toString(), synchronous = true)
        return (stash != null) to (session != null)
    }
}

internal class UnsupportedSetupSource : Exception()

internal fun serverURL(value: String): String {
    val address = value.trim()
    val uri = URI(address)
    require(uri.scheme in listOf("http", "https") && uri.host != null &&
        uri.userInfo == null && uri.query == null && uri.fragment == null)
    return address
}

/** Receiving end of RAVEDeviceSetup v1. Matches Apple's QR, HPKE context and framed reply. */
internal object DeviceSetupWire {
    const val SERVICE = "_hypnos-setup._tcp"
    const val MAX_FRAME = 256 * 1024
    val suite = HPKE(HPKE.mode_base, HPKE.kem_X25519_SHA256,
        HPKE.kdf_HKDF_SHA256, HPKE.aead_CHACHA20_POLY1305)
    fun info(instance: String) = "rave-setup v1 $SERVICE $instance".toByteArray()
    val replyContext = "reply".toByteArray()

    fun sealReply(plaintext: ByteArray, key: ByteArray): ByteArray {
        val nonce = ByteArray(12).also(SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance("ChaCha20-Poly1305")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "ChaCha20"), IvParameterSpec(nonce))
        return nonce + cipher.doFinal(plaintext)
    }
}

@Composable
internal fun DeviceSetupPanel(lifecycle: Lifecycle, onImport: (JSONObject) -> String, onClose: () -> Unit) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val importPayload by rememberUpdatedState(onImport)
    var retry by remember { mutableIntStateOf(0) }
    var code by remember { mutableStateOf<Bitmap?>(null) }
    var status by remember { mutableStateOf(context.getString(R.string.starting_device_setup)) }
    var finished by remember { mutableStateOf(false) }

    LaunchedEffect(retry, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            if (finished) return@repeatOnLifecycle
            code = null
            status = context.getString(R.string.starting_device_setup)
            try {
                receiveSetup(context, onCode = { code = it; status = "" }, onImport = { importPayload(it) })
                status = context.getString(R.string.settings_received)
                finished = true
            } catch (cancelled: kotlinx.coroutines.TimeoutCancellationException) {
                status = context.getString(R.string.setup_code_expired)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                status = context.getString(R.string.could_not_receive_settings_check_that_both_devices_are_on_)
            } finally {
                code = null
            }
        }
    }

    Column(Modifier.fillMaxWidth().padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(stringResource(R.string.device_setup))
        code?.let {
            Image(it.asImageBitmap(), contentDescription = stringResource(R.string.convolution_setup_qr_code), modifier = Modifier.size(300.dp))
            Text(stringResource(R.string.scan_the_code_from_convolution_on_your_other_device_to_sen))
        }
        if (status.isNotBlank()) Text(status)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            LabelButton(label = if (finished) stringResource(R.string.done) else stringResource(R.string.close), onClick = onClose, style = ButtonStyle.Secondary)
            if (code == null && !finished && !status.startsWith("Starting")) {
                LabelButton(label = stringResource(R.string.new_code), onClick = { retry++ })
            }
        }
    }
}

private suspend fun receiveSetup(
    context: Context,
    onCode: (Bitmap) -> Unit,
    onImport: (JSONObject) -> String,
) = withTimeout(180_000) {
    withContext(Dispatchers.IO) {
        val manager = context.getSystemService(NsdManager::class.java)
        val suite = DeviceSetupWire.suite
        val key = suite.generatePrivateKey()
        val publicKey = Base64.getUrlEncoder().withoutPadding().encodeToString(suite.serializePublicKey(key.public))
        ServerSocket(0).use { listener ->
            listener.soTimeout = 500
            val requested = NsdServiceInfo().apply {
                serviceName = "Setup " + "%08X".format(SecureRandom().nextInt())
                serviceType = DeviceSetupWire.SERVICE
                port = listener.localPort
            }
            var registration: NsdManager.RegistrationListener? = null
            try {
                val instance = withTimeout(10_000) {
                    suspendCancellableCoroutine { result ->
                        val callback = object : NsdManager.RegistrationListener {
                            override fun onServiceRegistered(info: NsdServiceInfo) {
                                if (result.isActive) result.resume(info.serviceName)
                            }
                            override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) {
                                if (result.isActive) result.resumeWithException(IllegalStateException("Registration failed"))
                            }
                            override fun onServiceUnregistered(info: NsdServiceInfo) = Unit
                            override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) = Unit
                        }
                        registration = callback
                        manager.registerService(requested, NsdManager.PROTOCOL_DNS_SD, callback)
                    }
                }
                val url = android.net.Uri.Builder().scheme("hypnos").authority("setup")
                    .appendQueryParameter("v", "1").appendQueryParameter("s", instance)
                    .appendQueryParameter("k", publicKey).build().toString()
                val bitmap = setupBitmap(url)
                withContext(Dispatchers.Main) { onCode(bitmap) }
                val info = DeviceSetupWire.info(instance)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val socket = try { listener.accept() } catch (_: SocketTimeoutException) { continue }
                    socket.use {
                        it.soTimeout = 3000
                        val received = try {
                            val bytes = readSetupFrame(it)
                            val envelope = JSONObject(String(bytes, Charsets.UTF_8))
                            require(envelope.getInt("v") == 1)
                            val decoder = Base64.getDecoder()
                            val recipient = suite.setupBaseR(decoder.decode(envelope.getString("enc")), key, info)
                            val payload = recipient.open(ByteArray(0), decoder.decode(envelope.getString("box")))
                            String(payload, Charsets.UTF_8) to recipient.export(DeviceSetupWire.replyContext, 32)
                        } catch (_: Exception) { null }
                        if (received != null) {
                            val message = withContext(Dispatchers.Main) {
                                try { onImport(JSONObject(received.first)) }
                                catch (_: UnsupportedSetupSource) { "Choose Stash or a signed-in Jellyfin account. Clear the other sources." }
                                catch (_: Exception) { "Convolution could not save the settings." }
                            }
                            val accepted = message.isEmpty()
                            val plaintext = JSONObject().put("ok", accepted)
                                .put("message", message.ifEmpty { "Received" }).toString().toByteArray()
                            val reply = DeviceSetupWire.sealReply(plaintext, received.second)
                            try {
                                DataOutputStream(it.getOutputStream()).apply { writeInt(reply.size); write(reply); flush() }
                            } catch (_: java.io.IOException) {
                                // The sender may disconnect after sending a valid payload.
                            }
                            if (accepted) return@withContext
                        }
                    }
                }
            } finally {
                registration?.let { runCatching { manager.unregisterService(it) } }
            }
        }
    }
}

private fun readSetupFrame(socket: Socket): ByteArray {
    val input = DataInputStream(socket.getInputStream())
    val deadline = android.os.SystemClock.elapsedRealtime() + 3000
    fun read(count: Int): ByteArray {
        val bytes = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val remaining = deadline - android.os.SystemClock.elapsedRealtime()
            if (remaining <= 0) throw SocketTimeoutException()
            socket.soTimeout = remaining.toInt()
            val read = input.read(bytes, offset, count - offset)
            if (read < 0) throw java.io.EOFException()
            offset += read
        }
        return bytes
    }
    val length = java.nio.ByteBuffer.wrap(read(4)).int
    require(length in 1..DeviceSetupWire.MAX_FRAME)
    return read(length)
}

private fun setupBitmap(url: String): Bitmap {
    val grid = QRCodeWriter().encode(url, BarcodeFormat.QR_CODE, 432, 432)
    val pixels = IntArray(grid.width * grid.height) { index ->
        if (grid[index % grid.width, index / grid.width]) Color.BLACK else Color.WHITE
    }
    return Bitmap.createBitmap(pixels, grid.width, grid.height, Bitmap.Config.ARGB_8888)
}
