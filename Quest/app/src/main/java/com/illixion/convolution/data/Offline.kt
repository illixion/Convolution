package com.illixion.convolution.data

import java.io.File
import java.net.URI
import java.security.MessageDigest
import kotlinx.serialization.json.*

/** A small persistent string map (SharedPreferences on the device). */
interface KeyValueStore {
    fun get(key: String): String?
    fun put(key: String, value: String?)
    fun keys(): Set<String>
}

/** How the platform's downloader sees one transfer. */
data class Transfer(
    val state: State,
    val bytes: Long = 0,
    val total: Long = 0,
    val reason: Int = 0,
    val path: String? = null,
) {
    enum class State { Pending, Running, Paused, Successful, Failed }
}

/** The platform's downloader (Android's DownloadManager). */
interface TransferGateway {
    fun enqueue(url: String, authorization: String, fileName: String, title: String): Long
    /** Null once the platform has forgotten the transfer. */
    fun query(id: Long): Transfer?
    fun remove(id: Long)
}

/** The account key the first Quest build used, so its downloads keep their owner. */
fun offlineScope(server: String, userId: String): String =
    MessageDigest.getInstance("SHA-256").digest("${server.trimEnd('/')}\n$userId".toByteArray())
        .joinToString("") { "%02x".format(it.toInt() and 0xff) }

/** A position watched offline, waiting to reach the server. */
data class PendingProgress(val seconds: Double, val played: Boolean, /** Seconds since 1970. */ val watchedAt: Long) {
    fun toJson() = buildJsonObject { put("seconds", seconds); put("played", played); put("watchedAt", watchedAt) }

    companion object {
        fun from(json: JsonObject) = PendingProgress(
            json.double("seconds") ?: 0.0, json.bool("played") ?: false, json.long("watchedAt") ?: 0)
    }
}

/** A download: what was asked for, and everything needed to play it without a server. */
data class OfflineRecord(
    val scope: String,
    val item: LibraryItem,
    val downloadId: Long,
    /** The playback plan without its server, account or token. */
    val plan: JsonObject,
    val subtitles: List<SubtitleTrack> = emptyList(),
    /** Set once the file has arrived. */
    val filePath: String? = null,
    val posterPath: String? = null,
    val resumeSeconds: Double? = null,
    val addedAt: Long = 0,
) {
    fun toJson() = buildJsonObject {
        put("scope", scope); put("item", item.toJson()); put("downloadId", downloadId); put("plan", plan)
        putJsonArray("subtitles") { subtitles.forEach { add(it.toJson()) } }
        filePath?.let { put("filePath", it) }
        posterPath?.let { put("posterPath", it) }
        resumeSeconds?.let { put("resumeSeconds", it) }
        put("addedAt", addedAt)
    }

    companion object {
        fun from(json: JsonObject): OfflineRecord? {
            return OfflineRecord(
                scope = json.string("scope") ?: return null,
                item = json.obj("item")?.let(LibraryItem::from) ?: return null,
                downloadId = json.long("downloadId") ?: return null,
                plan = json.obj("plan") ?: return null,
                subtitles = json.objects("subtitles").map(SubtitleTrack::from),
                filePath = json.string("filePath"),
                posterPath = json.string("posterPath"),
                resumeSeconds = json.double("resumeSeconds"),
                addedAt = json.long("addedAt") ?: 0,
            )
        }
    }
}

/** Plan fields that belong to a server stream, not to the file. */
private val SERVER_KEYS = setOf("authorization", "url", "server", "userID", "playSessionID", "position",
    "protocolVersion", "requestID", "logicalID", "subtitles", "levels", "audioChosen", "audioFormats", "audioFormat")

/**
 * The catalogue of downloads, readable with no account and no network.
 * [directory] holds the subtitle files and posters kept beside them.
 */
class OfflineLibrary(
    private val store: KeyValueStore,
    private val transfers: TransferGateway,
    private val directory: File,
) {
    private fun recordKey(scope: String, itemId: String) = "record:$scope:$itemId"
    private fun pendingKey(scope: String, itemId: String) = "pending:$scope:$itemId"

    /** One account's downloads, or with no scope every account's, newest first. */
    fun records(scope: String? = null): List<OfflineRecord> {
        val prefix = if (scope == null) "record:" else "record:$scope:"
        return store.keys().filter { it.startsWith(prefix) }
            .mapNotNull { key -> store.get(key)?.let(::parseObject)?.let(OfflineRecord::from) }
            .sortedWith(compareByDescending<OfflineRecord> { it.addedAt }.thenBy { it.item.id })
    }

    fun record(scope: String, itemId: String): OfflineRecord? =
        store.get(recordKey(scope, itemId))?.let(::parseObject)?.let(OfflineRecord::from)

    private fun save(record: OfflineRecord) =
        store.put(recordKey(record.scope, record.item.id), record.toJson().toString())

    fun entries(scope: String?): List<DownloadEntry> = records(scope).map { entry(it) }

    private fun entry(record: OfflineRecord): DownloadEntry {
        var current = record
        var transfer: Transfer? = null
        val status = if (current.filePath?.let { File(it).isFile } == true) DownloadStatus.Ready else {
            transfer = transfers.query(current.downloadId)
            when (transfer?.state) {
                Transfer.State.Pending, Transfer.State.Paused -> DownloadStatus.Queued
                Transfer.State.Running -> DownloadStatus.Running
                Transfer.State.Successful -> {
                    val path = transfer.path
                    if (path != null && File(path).isFile) {
                        current = current.copy(filePath = path)
                        save(current)
                        DownloadStatus.Ready
                    } else DownloadStatus.Failed
                }
                Transfer.State.Failed, null -> DownloadStatus.Failed
            }
        }
        val size = if (status == DownloadStatus.Ready) File(current.filePath!!).length() else 0
        return DownloadEntry(
            scope = current.scope, item = current.item, status = status,
            bytesDownloaded = transfer?.bytes ?: size, totalBytes = transfer?.total ?: size,
            reason = transfer?.reason ?: 0, posterPath = current.posterPath,
            subtitleCount = current.subtitles.count { it.filePath != null }, addedAt = current.addedAt,
            warnings = StreamInfo.from(current.plan.obj("streaming")).reasons,
        )
    }

    /** Starts a download; [playback] is the core's original-quality plan for the item. */
    fun add(access: Access, item: LibraryItem, playback: JsonObject, segments: JsonArray?,
            target: DownloadTarget, now: Long): OfflineRecord {
        record(access.scope, item.id)?.let(::discard)
        val fileName = "Convolution_${access.scope.take(16)}_${target.fileName}".replace("..", "")
        val id = transfers.enqueue(target.url, access.authorization, fileName, item.name)
        val plan = storedPlan(playback, segments)
        val record = OfflineRecord(
            scope = access.scope,
            item = item.copy(stereo = plan.string("stereo") ?: item.stereo),
            downloadId = id,
            plan = plan,
            subtitles = playback.objects("subtitles").map(SubtitleTrack::from).filter { it.playable },
            addedAt = now,
        )
        save(record)
        return record
    }

    private fun storedPlan(playback: JsonObject, segments: JsonArray?): JsonObject {
        val kept = LinkedHashMap<String, JsonElement>()
        playback.forEach { (key, value) -> if (key !in SERVER_KEYS) kept[key] = value }
        if (playback.bool("spatialVideo") == true) {
            // The download is the original MV-HEVC, which plays as one eye here,
            // not the side-by-side stream the plan describes.
            if (playback.string("stereo") == "FullSideBySide") {
                playback.int("width")?.let { kept["width"] = JsonPrimitive(it / 2) }
            }
            kept["stereo"] = JsonPrimitive("Mono")
            kept["spatialVideo"] = JsonPrimitive(false)
        }
        segments?.let { kept["segments"] = it }
        return JsonObject(kept)
    }

    /** Deletes a download. A position still to be sent is kept. */
    fun remove(scope: String, itemId: String) {
        record(scope, itemId)?.let(::discard)
    }

    private fun discard(record: OfflineRecord) {
        transfers.remove(record.downloadId)
        record.filePath?.let { File(it).delete() }
        record.subtitles.forEach { track -> track.filePath?.let { File(it).delete() } }
        record.posterPath?.let { File(it).delete() }
        store.put(recordKey(record.scope, record.item.id), null)
    }

    /** A plan that plays the downloaded file, or null when there is none ready. */
    fun plan(scope: String?, itemId: String, startOver: Boolean, logicalId: String): PlaybackPlan? {
        val found = records(scope).firstOrNull { it.item.id == itemId && entry(it).status == DownloadStatus.Ready }
            ?: return null
        val record = record(found.scope, itemId) ?: return null
        val path = record.filePath ?: return null
        val resume = if (startOver) 0.0
            else record.resumeSeconds ?: if (record.item.played) 0.0 else record.item.positionSeconds
        val tracks = record.subtitles.filter { it.filePath?.let { file -> File(file).isFile } == true }
        val original = StreamInfo.from(record.plan.obj("streaming"))
        val json = buildJsonObject {
            record.plan.forEach { (key, value) -> put(key, value) }
            put("url", URI("file", "", File(path).absolutePath, null).toString())
            put("authorization", ""); put("server", ""); put("userID", "")
            put("itemID", itemId)
            put("sourceID", record.plan.string("sourceID") ?: itemId)
            put("playSessionID", "offline-$logicalId")
            put("logicalID", logicalId)
            put("offline", true); put("offlineScope", record.scope)
            put("position", resume)
            if (record.item.durationSeconds > 0) put("runtimeSeconds", record.item.durationSeconds)
            putJsonArray("subtitles") { tracks.forEach { add(it.toJson()) } }
            put("autoQuality", false); put("transcoding", false); put("playMethod", "DirectPlay")
            // The file plays as it is; what it was planned to need stays as a warning.
            putJsonObject("streaming") {
                put("method", StreamMethod.DirectPlay.wire)
                putJsonArray("reasons") { original.reasons.forEach { add(it.wire) } }
                putJsonArray("notes") { original.notes.forEach { add(it.wire) } }
            }
        }
        return PlaybackPlan.from(json, record.item.name)
    }

    fun pending(scope: String, itemId: String): PendingProgress? =
        store.get(pendingKey(scope, itemId))?.let(::parseObject)?.let(PendingProgress::from)

    /**
     * Keeps a position watched from the file, to resume from and to send later.
     * Returns the download's item as it now stands.
     */
    fun recordProgress(scope: String, itemId: String, seconds: Double, durationSeconds: Double, ended: Boolean,
                       now: Long): LibraryItem? {
        if (!seconds.isFinite() || seconds < 0) return null
        val record = record(scope, itemId)
        val length = durationSeconds.takeIf { it > 0 } ?: record?.item?.durationSeconds ?: 0.0
        val finished = ended || (length > 0 && seconds >= length * 0.9)
        val position = if (finished) 0.0 else seconds
        val played = finished || pending(scope, itemId)?.played == true
        store.put(pendingKey(scope, itemId), PendingProgress(position, played, now / 1000).toJson().toString())
        if (record == null) return null
        val item = record.item.copy(positionSeconds = position, played = finished || record.item.played)
        save(record.copy(item = item, resumeSeconds = position))
        return item
    }

    /** Sends the waiting positions of one account, keeping what did not arrive. */
    suspend fun sync(scope: String, push: suspend (String, PendingProgress) -> Unit) {
        val prefix = "pending:$scope:"
        for (key in store.keys().filter { it.startsWith(prefix) }.sorted()) {
            val raw = store.get(key) ?: continue
            val progress = parseObject(raw)?.let(PendingProgress::from)
            if (progress == null) {
                store.put(key, null)
                continue
            }
            try {
                push(key.removePrefix(prefix), progress)
            } catch (e: CoreException) {
                if (e.isAuthFailure) throw e
                if (e.isUnreachable) return
                // A title gone from the server has nowhere to take its position.
                if (e.code != "http_404") continue
            }
            // A newer position recorded meanwhile stays for the next round.
            if (store.get(key) == raw) store.put(key, null)
        }
    }

    fun saveSubtitle(scope: String, itemId: String, index: Int, text: String) {
        val file = sidecar(scope, "${itemId}_$index.vtt")
        file.writeText(text)
        record(scope, itemId)?.let { record ->
            save(record.copy(subtitles = record.subtitles.map {
                if (it.index == index) it.copy(filePath = file.path) else it
            }))
        } ?: file.delete()
    }

    fun savePoster(scope: String, itemId: String, image: ByteArray) {
        val file = sidecar(scope, "$itemId.jpg")
        file.writeBytes(image)
        record(scope, itemId)?.let { save(it.copy(posterPath = file.path)) } ?: file.delete()
    }

    private fun sidecar(scope: String, name: String): File {
        directory.mkdirs()
        return File(directory, "${scope.take(16)}_$name".replace("/", "").replace("..", ""))
    }

    /** Adopts the first Quest build's per-account download preferences. */
    fun importLegacy(scope: String, values: Map<String, Any?>, now: Long) {
        for ((key, value) in values) {
            if (!key.startsWith("download_")) continue
            val itemId = key.removePrefix("download_")
            val downloadId = value as? Long ?: continue
            if (record(scope, itemId) != null) continue
            val old = (values["plan_$itemId"] as? String)?.let(::parseObject) ?: continue
            val plan = storedPlan(old, old["segments"] as? JsonArray)
            val resume = (values["offline_position_$itemId"] as? Long)?.let { it / 1000.0 }
            if (resume != null) {
                store.put(pendingKey(scope, itemId), PendingProgress(resume, false, now / 1000).toJson().toString())
            }
            val item = LibraryItem(
                id = itemId, name = old.string("name") ?: itemId, type = ItemType.Other,
                stereo = plan.string("stereo") ?: "Mono", positionSeconds = old.double("position") ?: 0.0,
                durationSeconds = old.double("runtimeSeconds") ?: 0.0,
            )
            save(OfflineRecord(scope, item, downloadId, plan, resumeSeconds = resume, addedAt = now))
        }
    }
}
