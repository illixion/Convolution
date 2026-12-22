package com.illixion.convolution.data.platform

import android.app.DownloadManager
import android.content.Context
import android.content.SharedPreferences
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.Environment
import com.illixion.convolution.AnalysisSettings
import com.illixion.convolution.CoreBridge
import com.illixion.convolution.JellyfinConnection
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.SetupStore
import com.illixion.convolution.StashConnection
import com.illixion.convolution.data.*
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject

/** The Android side of the data layer: preferences, downloads, codecs, secrets. */

class PreferencesStore(private val prefs: SharedPreferences) : KeyValueStore {
    override fun get(key: String): String? = prefs.all[key] as? String
    override fun put(key: String, value: String?) {
        prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
    }
    override fun keys(): Set<String> = prefs.all.keys
}

class DownloadManagerGateway(context: Context) : TransferGateway {
    private val app = context.applicationContext
    private val manager = app.getSystemService(DownloadManager::class.java)

    override fun enqueue(url: String, authorization: String, fileName: String, title: String): Long {
        // DownloadManager keeps an older file and renames the new one.
        app.getExternalFilesDir(Environment.DIRECTORY_MOVIES)?.let { File(it, fileName).delete() }
        return manager.enqueue(DownloadManager.Request(Uri.parse(url))
            .addRequestHeader("Authorization", authorization)
            .setTitle(title)
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalFilesDir(app, Environment.DIRECTORY_MOVIES, fileName))
    }

    override fun query(id: Long): Transfer? =
        manager.query(DownloadManager.Query().setFilterById(id))?.use { cursor ->
            if (!cursor.moveToFirst()) return null
            fun long(column: String) = cursor.getLong(cursor.getColumnIndexOrThrow(column))
            val state = when (long(DownloadManager.COLUMN_STATUS).toInt()) {
                DownloadManager.STATUS_PENDING -> Transfer.State.Pending
                DownloadManager.STATUS_PAUSED -> Transfer.State.Paused
                DownloadManager.STATUS_RUNNING -> Transfer.State.Running
                DownloadManager.STATUS_SUCCESSFUL -> Transfer.State.Successful
                else -> Transfer.State.Failed
            }
            val uri = cursor.getString(cursor.getColumnIndexOrThrow(DownloadManager.COLUMN_LOCAL_URI))
            Transfer(state, long(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR),
                maxOf(0, long(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)),
                long(DownloadManager.COLUMN_REASON).toInt(), uri?.let { Uri.parse(it).path })
        }

    override fun remove(id: Long) {
        manager.remove(id)
    }
}

/** The Jellyfin sign-in kept encrypted with the rest of the setup. */
class SetupCredentials(context: Context) : CredentialStore {
    private val app = context.applicationContext
    override fun load(): Credential? = try {
        SetupStore(app).jellyfin()?.let { Credential(it.server, it.userId, it.token) }
    } catch (e: Exception) {
        null
    }
    override fun save(credential: Credential) {
        try {
            SetupStore(app).saveJellyfin(JellyfinConnection(credential.server, credential.userId, credential.token))
        } catch (e: Exception) {
            android.util.Log.w("ConvolutionData", "credential_save_failed")
        }
    }
    override fun forget() {
        try { SetupStore(app).forgetJellyfin() } catch (e: Exception) { }
    }
}

class SetupStashCredentials(context: Context) : StashCredentialStore {
    private val app = context.applicationContext
    override fun load(): StashCredential? = try {
        SetupStore(app).stash()?.let { StashCredential(it.server, it.key) }
    } catch (e: Exception) {
        null
    }
    override fun save(credential: StashCredential) {
        try { SetupStore(app).saveStash(StashConnection(credential.server, credential.key)) } catch (e: Exception) { }
    }
    override fun forget() {
        try { SetupStore(app).forgetStash() } catch (e: Exception) { }
    }
}

private class AnalysisEnhancements(private val app: Context) : Enhancements {
    override var smoothMotion: Boolean
        get() = AnalysisSettings.smoothMotion(app)
        set(value) = AnalysisSettings.setSmoothMotion(app, value)
    override var aiHdr: Boolean
        get() = AnalysisSettings.aiHdr(app)
        set(value) = AnalysisSettings.setAiHdr(app, value)
}

class BridgeTransport : CoreTransport {
    override suspend fun send(request: String): String = withContext(Dispatchers.IO) {
        try {
            CoreBridge.callText(request)
        } catch (e: UnsatisfiedLinkError) {
            null
        } ?: throw CoreException("unavailable", "The Swift core is unavailable.")
    }
}

/** What MediaCodecList says this headset decodes. */
fun platformDecoders(): List<DecoderInfo> = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
    .filter { !it.isEncoder }
    .flatMap { codec ->
        codec.supportedTypes.mapNotNull { type ->
            val capabilities: MediaCodecInfo.CodecCapabilities = try {
                codec.getCapabilitiesForType(type)
            } catch (e: IllegalArgumentException) {
                return@mapNotNull null
            }
            val hardware = if (Build.VERSION.SDK_INT >= 29) codec.isHardwareAccelerated
                else !codec.name.startsWith("OMX.google.") && !codec.name.startsWith("c2.android.")
            DecoderInfo(
                mime = type,
                hardware = hardware,
                profiles = capabilities.profileLevels.map { it.profile },
                maxWidth = capabilities.videoCapabilities?.supportedWidths?.upper ?: 0,
                maxHeight = capabilities.videoCapabilities?.supportedHeights?.upper ?: 0,
                maxChannels = capabilities.audioCapabilities?.maxInputChannelCount ?: 0,
            )
        }
    }

private fun fetchImage(url: String, header: Pair<String, String>?): ByteArray? = try {
    val connection = URL(url).openConnection() as HttpURLConnection
    connection.connectTimeout = 15_000
    connection.readTimeout = 30_000
    header?.let { connection.setRequestProperty(it.first, it.second) }
    try {
        if (connection.responseCode != 200) null else connection.inputStream.use { it.readBytes() }
    } finally {
        connection.disconnect()
    }
} catch (e: IOException) {
    null
}

/** The app's one instance of each repository. Call on the main thread. */
object AppGraph {
    private var library: LibraryStore? = null
    private var stash: StashRepository? = null
    private var settings: SettingsRepository? = null
    private var capabilities: JsonObject? = null
    private val scope: CoroutineScope by lazy { MainScope() }
    private val core by lazy { CoreClient(BridgeTransport()) }
    /** Called when the account changes or leaves, for caches kept by screens. */
    @JvmStatic
    var onAccountGone: () -> Unit = {}

    /** The first Quest build's preference file. */
    private const val PREFERENCES = "com.illixion.convolution.MainActivity"

    private fun preferences(app: Context) = app.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    @JvmStatic
    fun settings(context: Context): SettingsRepository = settings ?: context.applicationContext.let { app ->
        SettingsRepository(PreferencesStore(preferences(app)), AnalysisEnhancements(app)).also { settings = it }
    }

    /** A quality picked in the player is the one the next title starts with. */
    @JvmStatic
    fun rememberQuality(context: Context, quality: String) =
        settings(context).update { copy(quality = StreamQuality.of(quality)) }

    /** The sound format asked for, by its wire name. */
    @JvmStatic
    fun rememberAudioFormat(context: Context, format: String) =
        settings(context).update { copy(audioFormat = AudioFormat.of(format)) }

    /** As does a subtitle language, or "off". */
    @JvmStatic
    fun rememberSubtitle(context: Context, language: String) =
        settings(context).update { copy(subtitleLanguage = language) }

    /** The headset's decoders, as the playback planner reads them. */
    @JvmStatic
    fun capabilities(context: Context): JsonObject = capabilities
        ?: deviceCapabilities(platformDecoders(), AnalysisSettings.displayIsHdr(context)).also { capabilities = it }

    /** The same report as text, for PlaybackSession's own requests. */
    @JvmStatic
    fun capabilitiesJson(context: Context): String = capabilities(context).toString()

    private fun deviceId(app: Context): String {
        val prefs = preferences(app)
        return prefs.getString("deviceID", null) ?: UUID.randomUUID().toString().also {
            prefs.edit().putString("deviceID", it).apply()
        }
    }

    @JvmStatic
    fun library(context: Context): LibraryStore = library ?: context.applicationContext.let { app ->
        val offline = OfflineLibrary(
            PreferencesStore(app.getSharedPreferences("offline-library", Context.MODE_PRIVATE)),
            DownloadManagerGateway(app), File(app.filesDir, "offline"),
        )
        importLegacyDownloads(app, offline)
        LibraryStore(
            service = JellyfinService(core) { capabilities(app) },
            credentials = SetupCredentials(app),
            settingsStore = settings(app),
            offline = offline,
            deviceId = deviceId(app),
            scope = scope,
            fetch = { url, authorization ->
                withContext(Dispatchers.IO) { fetchImage(url, authorization?.let { "Authorization" to it }) }
            },
            accountGone = {
                onAccountGone()
                // A stream carries the account's token; a downloaded file doesn't.
                PlaybackSession.current()?.takeIf { !it.isOffline }?.close()
            },
        ).also { library = it }
    }

    @JvmStatic
    fun stash(context: Context): StashRepository = stash ?: context.applicationContext.let { app ->
        StashRepository(core, SetupStashCredentials(app), scope).also { stash = it }
    }

    /** Downloads the first build recorded per account, in one preference file each. */
    private fun importLegacyDownloads(app: Context, offline: OfflineLibrary) {
        val files = File(app.applicationInfo.dataDir, "shared_prefs").list() ?: return
        for (file in files) {
            val name = file.removeSuffix(".xml")
            if (name == file || !name.startsWith("library-downloads-")) continue
            val prefs = app.getSharedPreferences(name, Context.MODE_PRIVATE)
            val values = prefs.all
            if (values.isEmpty()) continue
            offline.importLegacy(name.removePrefix("library-downloads-"), values, System.currentTimeMillis())
            prefs.edit().clear().apply()
        }
    }
}
