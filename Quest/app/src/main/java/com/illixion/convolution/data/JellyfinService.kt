package com.illixion.convolution.data

import kotlinx.serialization.json.*

/** A signed-in account and the header its requests carry. */
data class Access(val account: Account, val authorization: String) {
    /** The account's key for what is kept on the device. */
    val scope: String = offlineScope(account.server, account.userId)
}

data class ItemPage(val items: List<LibraryItem>, val total: Int, val nextStartIndex: Int?)

data class LoginReply(val userId: String, val userName: String, val token: String)

data class DownloadTarget(val url: String, val fileName: String)

/** What the planner is asked for one stream. */
data class StreamRequest(
    val quality: StreamQuality = StreamQuality.Auto,
    val audioIndex: Int? = null,
    val audioLanguage: String = "",
    /** A picture subtitle track to burn in. */
    val subtitleIndex: Int? = null,
    val position: Double? = null,
    val audioFormat: AudioFormat = AudioFormat.Automatic,
)

const val PAGE_SIZE = 40

/** Typed requests to the Jellyfin half of the Swift core. */
class JellyfinService(private val core: CoreClient, private val capabilities: () -> JsonObject?) {
    private suspend fun call(access: Access, operation: String, build: JsonObjectBuilder.() -> Unit = {}): JsonObject =
        core.call(operation) {
            put("server", access.account.server)
            put("authorization", access.authorization)
            put("userID", access.account.userId)
            build()
        }

    suspend fun login(server: String, authorization: String, username: String, password: String): LoginReply {
        val reply = core.call("login") {
            put("server", server); put("authorization", authorization)
            put("username", username); put("password", password)
        }
        return LoginReply(reply.required("userID"), reply.string("userName").orEmpty(), reply.required("accessToken"))
    }

    suspend fun home(access: Access): HomeState {
        val reply = call(access, "home")
        return HomeState(
            featured = reply.items("featured"),
            shelves = reply.objects("shelves").map {
                Shelf(it.string("id").orEmpty(), it.string("title").orEmpty(), it.items())
            },
            incomplete = reply.bool("incomplete") ?: false,
            loaded = true,
        )
    }

    suspend fun browse(
        access: Access, types: List<ItemType>, start: Int, sortBy: String = "SortName",
        parentId: String? = null, recursive: Boolean = true, term: String? = null, descending: Boolean = false,
    ): ItemPage = page(call(access, "browse") {
        putJsonArray("itemTypes") { types.forEach { add(it.name) } }
        put("startIndex", start); put("limit", PAGE_SIZE); put("sortBy", sortBy); put("recursive", recursive)
        if (descending) put("sortDescending", true)
        parentId?.let { put("parentID", it) }
        term?.let { put("text", it) }
    })

    suspend fun item(access: Access, itemId: String): LibraryItem {
        val reply = call(access, "item") { put("itemID", itemId) }
        return LibraryItem.from(reply.obj("item") ?: throw CoreException("bad_reply", "The item is missing."))
    }

    suspend fun seasons(access: Access, seriesId: String): List<LibraryItem> =
        call(access, "seasons") { put("seriesID", seriesId) }.items()

    suspend fun episodes(access: Access, seriesId: String, seasonId: String?, start: Int): ItemPage =
        page(call(access, "episodes") {
            put("seriesID", seriesId); put("startIndex", start); put("limit", PAGE_SIZE)
            seasonId?.let { put("seasonID", it) }
        })

    suspend fun nextUp(access: Access, seriesId: String): LibraryItem? =
        call(access, "nextUp") { put("seriesID", seriesId) }.items().firstOrNull()

    suspend fun setState(access: Access, itemId: String, favorite: Boolean?, played: Boolean?) {
        call(access, "state") {
            put("itemID", itemId)
            favorite?.let { put("favorite", it) }
            played?.let { put("played", it) }
        }
    }

    suspend fun playback(access: Access, itemId: String, request: StreamRequest): JsonObject =
        call(access, "playback") {
            put("itemID", itemId); put("quality", request.quality.wire)
            request.audioIndex?.let { put("audioIndex", it) }
            if (request.audioLanguage.isNotEmpty()) put("audioLanguage", request.audioLanguage)
            request.subtitleIndex?.let { put("subtitleIndex", it) }
            request.position?.let { put("position", it) }
            if (request.audioFormat != AudioFormat.Automatic) put("audioPreference", request.audioFormat.wire)
            capabilities()?.let { put("capabilities", it) }
        }

    /**
     * The file's facts and how each quality would deliver it, without starting a
     * stream. [audioIndex] and [subtitleIndex] (a picture track, burned in) make
     * the prediction for those choices.
     */
    suspend fun mediaInfo(access: Access, itemId: String, quality: StreamQuality, audioLanguage: String,
                          audioIndex: Int? = null, subtitleIndex: Int? = null,
                          audioFormat: AudioFormat = AudioFormat.Automatic): MediaInfo =
        MediaInfo.from(call(access, "mediaInfo") {
            put("itemID", itemId); put("quality", quality.wire)
            if (audioLanguage.isNotEmpty()) put("audioLanguage", audioLanguage)
            audioIndex?.let { put("audioIndex", it) }
            subtitleIndex?.let { put("subtitleIndex", it) }
            if (audioFormat != AudioFormat.Automatic) put("audioPreference", audioFormat.wire)
            capabilities()?.let { put("capabilities", it) }
        })

    /** "More Like This" for a title or a series. */
    suspend fun similar(access: Access, itemId: String): List<LibraryItem> =
        call(access, "similar") { put("itemID", itemId) }.items()

    /** Null when the server isn't converting anything for this headset. */
    suspend fun transcodingInfo(access: Access): TranscodingInfo? =
        call(access, "transcodingInfo").obj("transcoding")?.let(TranscodingInfo::from)

    suspend fun segments(access: Access, itemId: String): JsonArray =
        call(access, "segments") { put("itemID", itemId) }["segments"] as? JsonArray ?: JsonArray(emptyList())

    suspend fun downloadTarget(access: Access, itemId: String): DownloadTarget {
        val reply = call(access, "download") { put("itemID", itemId) }
        return DownloadTarget(reply.required("url"), reply.required("fileName"))
    }

    suspend fun subtitleFile(access: Access, itemId: String, sourceId: String, index: Int): String =
        call(access, "subtitleFile") {
            put("itemID", itemId); put("sourceID", sourceId); put("trackIndex", index)
        }.required("text")

    suspend fun offlineProgress(access: Access, itemId: String, progress: PendingProgress) {
        call(access, "offlineProgress") {
            put("itemID", itemId); put("position", progress.seconds); put("played", progress.played)
            put("watchedAt", progress.watchedAt)
        }
    }

    private fun page(reply: JsonObject) =
        ItemPage(reply.items(), reply.int("totalCount") ?: 0, reply.int("nextStartIndex"))

    private fun JsonObject.required(key: String) =
        string(key) ?: throw CoreException("bad_reply", "The core's reply lacks $key.")
}
