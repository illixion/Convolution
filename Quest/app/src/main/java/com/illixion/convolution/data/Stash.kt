package com.illixion.convolution.data

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.json.*

data class StashCredential(val server: String, val key: String) {
    /** The header Stash URLs need when it has a login: name and value, or null without a key. */
    val header: Pair<String, String>?
        get() = key.takeIf { it.isNotEmpty() }
            ?.let { (if (it.lowercase().startsWith("bearer ")) "Authorization" else "ApiKey") to it }
}

interface StashCredentialStore {
    fun load(): StashCredential?
    fun save(credential: StashCredential)
    fun forget()
}

data class StashPicture(
    val id: String,
    val title: String,
    /** 0 when Stash has no size for it. */
    val width: Int,
    val height: Int,
    /** The picture's date, or when it was added. */
    val date: String,
    val thumbnailUrl: String,
    val imageUrl: String,
)

data class StashAlbum(val id: String, val title: String, val thumbnailUrl: String, val count: Int)

enum class StashSort(val wire: String) {
    Added("created_at"), Date("date"), Title("title"), Rating("rating"), Size("filesize"), Random("random")
}

data class StashQuery(
    val term: String = "",
    val albumId: String? = null,
    val sort: StashSort = StashSort.Added,
    val descending: Boolean = true,
)

data class StashPaged<T>(
    val items: List<T> = emptyList(),
    val total: Int = 0,
    /** The last page loaded, from 1. */
    val page: Int = 0,
    val loading: Boolean = false,
    val loaded: Boolean = false,
    val error: CoreError? = null,
) {
    val canLoadMore: Boolean get() = loaded && !loading && items.size < total
}

data class StashState(
    /** Null until a server is set up. */
    val server: String? = null,
    /** The pictures shown: what is in [query]. */
    val query: StashQuery = StashQuery(),
    val pictures: StashPaged<StashPicture> = StashPaged(),
    val albumTerm: String = "",
    val albums: StashPaged<StashAlbum> = StashPaged(),
    val connecting: Boolean = false,
    /** Why the last connection attempt failed; nothing was saved. */
    val connectError: CoreError? = null,
)

const val STASH_PAGE_SIZE = 40
private const val KEPT_LISTS = 8
private const val KEPT_MILLIS = 5 * 60_000L

/** Stash pictures and albums, through the Swift core. */
class StashRepository(
    private val core: CoreClient,
    private val credentials: StashCredentialStore,
    private val scope: CoroutineScope,
    /** Milliseconds, for how long a list put aside stays good. */
    private val clock: () -> Long = System::currentTimeMillis,
) {
    private class Kept(val pictures: StashPaged<StashPicture>, val at: Long)

    private val state = MutableStateFlow(StashState())
    /** Lists shown before, oldest first: going back to one shows it without asking again. */
    private val kept = LinkedHashMap<StashQuery, Kept>()
    val stash = state.asStateFlow()
    private var pictureJob: Job? = null
    private var albumJob: Job? = null
    private var connectJob: Job? = null
    private var credential: StashCredential? = null

    /** The header image requests need; null without a key. */
    val header: Pair<String, String>? get() = credential?.header

    /** Reads the saved server again: another screen may have set one up. */
    fun refresh() {
        val saved = credentials.load()
        if (saved == credential && saved?.server == state.value.server) return
        drop()
        credential = saved
        state.value = StashState(server = saved?.server)
    }

    private fun drop() {
        pictureJob?.cancel()
        albumJob?.cancel()
        kept.clear()
    }

    private suspend fun request(target: StashCredential, operation: String, build: JsonObjectBuilder.() -> Unit = {}) =
        core.call(operation) { put("server", target.server); put("stashKey", target.key); build() }

    /** Tries a server and saves it only when it answers. */
    fun connect(server: String, key: String) {
        val address = serverAddress(server)
        if (address == null) {
            state.update { it.copy(connectError = CoreError("invalid_address", "Enter a Stash server URL.")) }
            return
        }
        val target = StashCredential(address, key.trim())
        connectJob?.cancel()
        state.update { it.copy(connecting = true, connectError = null) }
        connectJob = scope.launch {
            try {
                request(target, "stashTest")
                credentials.save(target)
                drop()
                credential = target
                state.value = StashState(server = address)
            } catch (e: CoreException) {
                state.update { it.copy(connecting = false, connectError = e.toError()) }
            }
        }
    }

    /** Asks the saved server whether it answers; nothing changes either way. Null when it does. */
    suspend fun check(): CoreError? {
        val target = credential ?: return CoreError("invalid_address", "Enter a Stash server URL.")
        return try {
            request(target, "stashTest")
            null
        } catch (e: CoreException) {
            e.toError()
        }
    }

    fun remove() {
        connectJob?.cancel()
        drop()
        credentials.forget()
        credential = null
        state.value = StashState()
    }

    /**
     * Shows the pictures a query selects, from the first page, or the pages it
     * already had if it was shown lately: an album and the grid it was opened
     * from must not fetch each other away.
     */
    fun show(query: StashQuery) {
        val old = state.value
        if (query == old.query && old.pictures.loaded) return
        pictureJob?.cancel()
        if (query != old.query && old.pictures.loaded) {
            kept.remove(old.query)
            kept[old.query] = Kept(old.pictures.copy(loading = false, error = null), clock())
            while (kept.size > KEPT_LISTS) kept.remove(kept.keys.first())
        }
        val back = kept.remove(query)?.takeIf { clock() - it.at < KEPT_MILLIS }?.pictures
        state.update { it.copy(query = query, pictures = back ?: StashPaged()) }
        if (back == null) loadMorePictures()
    }

    fun loadMorePictures() {
        val target = credential ?: return
        val current = state.value.pictures
        if (current.loading || (current.loaded && !current.canLoadMore)) return
        val query = state.value.query
        val page = if (current.loaded) current.page + 1 else 1
        state.update { it.copy(pictures = current.copy(loading = true, error = null)) }
        pictureJob = scope.launch {
            try {
                val reply = request(target, "stashPictures") {
                    put("page", page); put("limit", STASH_PAGE_SIZE); put("sortBy", query.sort.wire)
                    put("sortDescending", query.descending)
                    if (query.term.isNotBlank()) put("text", query.term.trim())
                    query.albumId?.let { put("parentID", it) }
                }
                val found = reply.objects("items").map {
                    StashPicture(it.string("id").orEmpty(), it.string("title").orEmpty(), it.int("width") ?: 0,
                        it.int("height") ?: 0, it.string("date").orEmpty(), it.string("thumbnail").orEmpty(),
                        it.string("image").orEmpty())
                }
                state.update {
                    val items = (it.pictures.items + found).distinctBy { picture -> picture.id }
                    // A page that adds nothing ends the list, whatever the count says.
                    val total = if (found.isEmpty()) items.size else reply.int("count") ?: items.size
                    it.copy(pictures = StashPaged(items, total, page, loaded = true))
                }
            } catch (e: CoreException) {
                state.update { it.copy(pictures = it.pictures.copy(loading = false, error = e.toError())) }
            }
        }
    }

    fun showAlbums(term: String = "") {
        if (term == state.value.albumTerm && state.value.albums.loaded) return
        albumJob?.cancel()
        state.update { it.copy(albumTerm = term, albums = StashPaged()) }
        loadMoreAlbums()
    }

    fun loadMoreAlbums() {
        val target = credential ?: return
        val current = state.value.albums
        if (current.loading || (current.loaded && !current.canLoadMore)) return
        val term = state.value.albumTerm
        val page = if (current.loaded) current.page + 1 else 1
        state.update { it.copy(albums = current.copy(loading = true, error = null)) }
        albumJob = scope.launch {
            try {
                val reply = request(target, "stashAlbums") {
                    put("page", page); put("limit", STASH_PAGE_SIZE)
                    if (term.isNotBlank()) put("text", term.trim())
                }
                val found = reply.objects("items").map {
                    StashAlbum(it.string("id").orEmpty(), it.string("title").orEmpty(),
                        it.string("thumbnail").orEmpty(), it.int("count") ?: 0)
                }
                state.update {
                    val items = (it.albums.items + found).distinctBy { album -> album.id }
                    val total = if (found.isEmpty()) items.size else reply.int("count") ?: items.size
                    it.copy(albums = StashPaged(items, total, page, loaded = true))
                }
            } catch (e: CoreException) {
                state.update { it.copy(albums = it.albums.copy(loading = false, error = e.toError())) }
            }
        }
    }
}
