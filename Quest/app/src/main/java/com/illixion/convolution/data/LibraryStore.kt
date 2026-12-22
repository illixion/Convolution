package com.illixion.convolution.data

import java.io.File
import java.io.IOException
import java.net.URI
import java.net.URLEncoder
import java.util.UUID
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.*

/** The saved sign-in (encrypted on the device). */
data class Credential(val server: String, val userId: String, val token: String)

interface CredentialStore {
    fun load(): Credential?
    fun save(credential: Credential)
    fun forget()
}

/**
 * The Jellyfin library, as the UI sees it: immutable snapshots that change over
 * time, and requests that never return anything directly.
 */
interface LibraryApi {
    val auth: StateFlow<AuthState>
    val library: StateFlow<LibraryState>
    val downloads: StateFlow<List<DownloadEntry>>
    val settings: StateFlow<AppSettings>
    val notice: StateFlow<Notice?>
    /** A plan waiting to be opened in a player; call [playRequestHandled] once taken. */
    val playRequest: StateFlow<PlaybackPlan?>

    /** Restores a saved sign-in and lists downloads. Safe to call on every launch and resume. */
    fun start()
    fun signIn(server: String, username: String, password: String, remember: Boolean)
    /** Tries an unreachable saved server again. */
    fun reconnect()
    fun signOut()
    /** The saved account was written by something else (Device Setup): switch to it. */
    fun accountReplaced()
    fun hasSavedAccount(): Boolean
    fun updateSettings(change: AppSettings.() -> AppSettings)

    fun refreshHome()
    fun openCatalog(kind: Catalog)
    fun loadMore(kind: Catalog)
    fun refreshCatalog(kind: Catalog)
    /**
     * Orders the browsed catalogs. Those loaded in another order are dropped, so
     * the next [openCatalog] starts again from the first page.
     */
    fun sortCatalogs(sort: CatalogSort) {}
    fun search(term: String)
    fun loadMoreSearch()
    /** Fills library.series[id] for a series, or the series of an episode or season. */
    fun openSeries(item: LibraryItem)
    fun selectSeason(seriesId: String, seasonId: String)
    fun loadMoreEpisodes(seriesId: String)
    fun openCollection(item: LibraryItem)
    fun loadMoreCollection(collectionId: String)
    /**
     * Fills library.details[id] with the file's facts and refreshes the item.
     * [audioIndex], [burnSubtitleIndex] and [audioFormat] predict the stream for those choices.
     */
    fun openDetail(itemId: String, audioIndex: Int? = null, burnSubtitleIndex: Int? = null,
                   audioFormat: AudioFormat? = null)

    fun setFavorite(item: LibraryItem, favorite: Boolean)
    fun setPlayed(item: LibraryItem, played: Boolean)

    /**
     * Prepares a plan and publishes it in [playRequest]. A downloaded copy is
     * used when nothing about the stream was chosen. A series plays its next
     * episode. [quality] is remembered when given, unless [rememberQuality] is
     * false (a choice for this play only). [audioFormat] is for this play.
     */
    fun play(item: LibraryItem, quality: StreamQuality? = null, audioIndex: Int? = null,
             subtitleIndex: Int? = null, startOver: Boolean = false, rememberQuality: Boolean = true,
             audioFormat: AudioFormat? = null)
    fun playRequestHandled()
    /** The plan as PlaybackSession opens it with this text subtitle track (-1 for none). */
    fun chooseSubtitle(plan: PlaybackPlan, index: Int): String
    /** Null when the server isn't converting this headset's stream, or can't say. */
    suspend fun transcodingInfo(): TranscodingInfo?

    fun download(item: LibraryItem)
    fun removeDownload(entry: DownloadEntry)
    fun retryDownload(entry: DownloadEntry)
    fun refreshDownloads()

    fun artwork(item: LibraryItem, kind: ArtworkKind, maxWidth: Int): ArtworkRequest?
    /** The image's bytes, or null when it can't be had. */
    suspend fun image(request: ArtworkRequest): ByteArray?
}

/** What playback tells the library. */
interface PlaybackEvents {
    fun offlineProgress(scope: String, itemId: String, seconds: Double, durationSeconds: Double, ended: Boolean)
    fun stopped(itemId: String, userId: String)
}

private const val KEPT_PAGES = 16

class LibraryStore(
    private val service: JellyfinService,
    private val credentials: CredentialStore,
    private val settingsStore: SettingsRepository,
    private val offline: OfflineLibrary,
    private val deviceId: String,
    /** Main-thread scope: every state change happens on it. */
    private val scope: CoroutineScope,
    private val fetch: suspend (url: String, authorization: String?) -> ByteArray?,
    private val now: () -> Long = System::currentTimeMillis,
    /** The account changed or left: drop what was made with it. */
    private val accountGone: () -> Unit = {},
) : LibraryApi, PlaybackEvents {
    private val authState = MutableStateFlow<AuthState>(AuthState.SignedOut())
    private val libraryState = MutableStateFlow(LibraryState())
    private val downloadState = MutableStateFlow<List<DownloadEntry>>(emptyList())
    private val noticeState = MutableStateFlow<Notice?>(null)
    private val playState = MutableStateFlow<PlaybackPlan?>(null)
    override val auth = authState.asStateFlow()
    override val library = libraryState.asStateFlow()
    override val downloads = downloadState.asStateFlow()
    override val settings = settingsStore.settings
    override val notice = noticeState.asStateFlow()
    override val playRequest = playState.asStateFlow()

    private var access: Access? = null
    /** Everything started for an account dies with it, so nothing stale lands. */
    private var accountJob = SupervisorJob(scope.coroutineContext[Job])
    private var accountScope = CoroutineScope(scope.coroutineContext + accountJob)
    private var connecting: Job? = null
    private var polling: Job? = null
    private val jobs = HashMap<String, Job>()
    private val stateWrites = Mutex()
    private val syncing = Mutex()

    private fun authorization(token: String?) =
        "MediaBrowser Client=\"Convolution\", Device=\"Quest\", DeviceId=\"$deviceId\", Version=\"0.2\"" +
            (token?.let { ", Token=\"$it\"" } ?: "")

    private fun tell(notice: Notice) {
        noticeState.value = notice
    }

    private fun update(change: LibraryState.() -> LibraryState) = libraryState.update(change)

    private fun inAccount(key: String? = null, block: suspend CoroutineScope.(Access) -> Unit): Job? {
        val current = access ?: return null
        key?.let { jobs.remove(it)?.cancel() }
        val job = accountScope.launch { block(current) }
        key?.let { jobs[it] = job }
        return job
    }

    /** A refused sign-in ends the account's session; anything else is the caller's to show. */
    private fun failed(error: CoreException, show: (CoreError) -> Unit) {
        if (error.isAuthFailure) expire(error.toError()) else show(error.toError())
    }

    // Sign-in

    override fun hasSavedAccount() = credentials.load() != null

    override fun accountReplaced() {
        connecting?.cancel()
        dropAccount()
        authState.value = AuthState.SignedOut()
        credentials.load()?.let(::restore)
    }

    override fun start() {
        refreshDownloads()
        val state = authState.value
        if (state is AuthState.SignedIn || state is AuthState.Connecting) return
        if (state is AuthState.SignedOut && state.error != null) return
        credentials.load()?.let(::restore)
    }

    override fun reconnect() {
        if (authState.value is AuthState.SignedIn) return
        credentials.load()?.let(::restore)
    }

    private fun restore(saved: Credential) {
        connecting?.cancel()
        val account = Account(saved.server, saved.userId, settingsStore.current.userName)
        val restoring = Access(account, authorization(saved.token))
        access = restoring
        authState.value = AuthState.Connecting(saved.server, true)
        refreshDownloads()
        connecting = accountScope.launch {
            try {
                val home = service.home(restoring)
                authState.value = AuthState.SignedIn(account)
                update { copy(home = home) }
                syncOffline()
            } catch (e: CoreException) {
                failed(e) { authState.value = AuthState.Unreachable(account, it) }
            }
        }
    }

    override fun signIn(server: String, username: String, password: String, remember: Boolean) {
        val address = serverAddress(server)
        if (address == null || username.isBlank()) {
            tell(Notice.Failed(Action.SignIn, CoreError("invalid_address", "Enter a server address and a user name.")))
            return
        }
        // Nothing of the current account changes until the new one is accepted.
        val before = authState.value.takeUnless { it is AuthState.Connecting } ?: AuthState.SignedOut()
        connecting?.cancel()
        authState.value = AuthState.Connecting(address, false)
        connecting = scope.launch {
            try {
                val reply = service.login(address, authorization(null), username.trim(), password)
                val account = Account(address, reply.userId, reply.userName.ifEmpty { username.trim() })
                commit(account, reply.token, remember)
            } catch (e: CoreException) {
                authState.value = if (before is AuthState.SignedOut) AuthState.SignedOut(e.toError()) else before
                tell(Notice.Failed(Action.SignIn, e.toError()))
            }
        }
    }

    private fun commit(account: Account, token: String, remember: Boolean) {
        dropAccount()
        access = Access(account, authorization(token))
        if (remember) credentials.save(Credential(account.server, account.userId, token)) else credentials.forget()
        settingsStore.update { copy(server = account.server, userName = account.userName) }
        authState.value = AuthState.SignedIn(account)
        tell(Notice.Connected)
        refreshHome()
        refreshDownloads()
        inAccount { syncOffline() }
    }

    private fun dropAccount() {
        val had = access != null
        accountJob.cancel()
        accountJob = SupervisorJob(scope.coroutineContext[Job])
        accountScope = CoroutineScope(scope.coroutineContext + accountJob)
        jobs.clear()
        access = null
        libraryState.value = LibraryState()
        playState.value = null
        noticeState.value = null
        if (had) accountGone()
    }

    override fun signOut() {
        connecting?.cancel()
        dropAccount()
        credentials.forget()
        settingsStore.update { copy(userName = "") }
        authState.value = AuthState.SignedOut()
        refreshDownloads()
    }

    private fun expire(error: CoreError) {
        // The saved token stays: a server can refuse it for reasons that pass.
        dropAccount()
        authState.value = AuthState.SignedOut(error)
        refreshDownloads()
    }

    override fun updateSettings(change: AppSettings.() -> AppSettings) = settingsStore.update(change)

    // Lists

    override fun refreshHome() {
        update { copy(home = home.copy(loading = true, error = null)) }
        inAccount("home") { access ->
            try {
                val home = service.home(access)
                update { copy(home = home) }
            } catch (e: CoreException) {
                failed(e) { update { copy(home = home.copy(loading = false, error = it)) } }
            }
        }
    }

    /** Loads the first page, or the next one, of the list [read] finds in the state. */
    private fun loadPage(
        key: String, reset: Boolean, read: LibraryState.() -> PagedList?, write: LibraryState.(PagedList) -> LibraryState,
        request: suspend (Access, Int) -> ItemPage,
    ) {
        val current = libraryState.value.read() ?: return
        if (!reset && (current.loading || (current.loaded && current.nextStartIndex == null))) return
        if (access == null) return
        val start = if (reset || !current.loaded) 0 else current.nextStartIndex ?: 0
        update { write(current.copy(loading = true, error = null)) }
        inAccount(key) { access ->
            try {
                val page = request(access, start)
                update {
                    val list = read() ?: return@update this
                    val items = if (start == 0) page.items else (list.items + page.items).distinctBy { it.id }
                    write(PagedList(items, page.total, page.nextStartIndex, loading = false, loaded = true))
                }
            } catch (e: CoreException) {
                failed(e) { error -> update { read()?.let { write(it.copy(loading = false, error = error)) } ?: this } }
            }
        }
    }

    private fun catalogPage(kind: Catalog, reset: Boolean) = loadPage(
        "catalog:$kind", reset, { catalog(kind) }, { copy(catalogs = catalogs + (kind to it)) },
    ) { access, start ->
        // Episodes stay in series and episode order whatever is chosen.
        val sort = libraryState.value.sort.takeIf { kind != Catalog.Episodes }
        service.browse(access, kind.types, start, sort?.wire ?: kind.sortBy, descending = sort?.descending ?: false)
    }

    override fun sortCatalogs(sort: CatalogSort) {
        if (libraryState.value.sort == sort) return
        val dropped = Catalog.entries.filter { it != Catalog.Episodes }
        dropped.forEach { jobs.remove("catalog:$it")?.cancel() }
        update { copy(sort = sort, catalogs = catalogs - dropped.toSet()) }
    }

    override fun openCatalog(kind: Catalog) {
        if (!libraryState.value.catalog(kind).loaded) loadMore(kind)
    }

    override fun loadMore(kind: Catalog) = catalogPage(kind, false)

    override fun refreshCatalog(kind: Catalog) = catalogPage(kind, true)

    private fun searchPage(term: String, reset: Boolean) = loadPage(
        "search", reset, { search.results }, { copy(search = search.copy(results = it)) },
    ) { access, start ->
        service.browse(access, listOf(ItemType.Movie, ItemType.Series, ItemType.Episode, ItemType.BoxSet), start,
                       term = term)
    }

    override fun search(term: String) {
        val wanted = term.trim()
        if (wanted == libraryState.value.search.term && libraryState.value.search.results.error == null) return
        jobs.remove("search")?.cancel()
        update { copy(search = SearchState(wanted)) }
        if (wanted.isNotEmpty()) searchPage(wanted, true)
    }

    override fun loadMoreSearch() {
        val term = libraryState.value.search.term
        if (term.isNotEmpty()) searchPage(term, false)
    }

    private fun <T> Map<String, T>.with(key: String, value: T): Map<String, T> {
        val kept = LinkedHashMap(this)
        kept.remove(key)
        kept[key] = value
        while (kept.size > KEPT_PAGES) kept.remove(kept.keys.first())
        return kept
    }

    private fun updateSeries(id: String, change: SeriesState.() -> SeriesState) = update {
        series[id]?.let { copy(series = series + (id to it.change())) } ?: this
    }

    override fun openSeries(item: LibraryItem) {
        val id = if (item.type == ItemType.Series) item.id else item.seriesId
        if (id.isEmpty() || access == null) return
        val known = libraryState.value.series[id]
        val placeholder = if (item.type == ItemType.Series) item
            else LibraryItem(id = id, name = item.seriesName, type = ItemType.Series)
        val start = known?.copy(series = if (item.type == ItemType.Series) item else known.series,
                                loadingSeasons = known.seasons.isEmpty(), error = null)
            ?: SeriesState(placeholder)
        update { copy(series = series.with(id, start)) }
        inAccount("series:$id") { access ->
            try {
                if (item.type != ItemType.Series && known == null) {
                    val series = service.item(access, id)
                    updateSeries(id) { copy(series = series) }
                }
                val seasons = service.seasons(access, id)
                val next = service.nextUp(access, id)
                val selected = libraryState.value.series[id]?.selectedSeasonId
                    ?: item.seasonId.takeIf { it.isNotEmpty() }
                    ?: next?.seasonId?.takeIf { it.isNotEmpty() }
                    // Season 0 holds the specials.
                    ?: (seasons.firstOrNull { it.seasonNumber > 0 } ?: seasons.firstOrNull())?.id
                updateSeries(id) {
                    copy(seasons = seasons, nextUp = next, selectedSeasonId = selected, loadingSeasons = false)
                }
                episodePage(id, true)
            } catch (e: CoreException) {
                failed(e) { updateSeries(id) { copy(loadingSeasons = false, error = it) } }
            }
        }
    }

    private fun episodePage(seriesId: String, reset: Boolean) {
        val season = libraryState.value.series[seriesId]?.selectedSeasonId
        loadPage(
            "episodes:$seriesId", reset, { series[seriesId]?.episodes },
            { page -> series[seriesId]?.let { copy(series = series + (seriesId to it.copy(episodes = page))) } ?: this },
        ) { access, start -> service.episodes(access, seriesId, season, start) }
    }

    override fun selectSeason(seriesId: String, seasonId: String) {
        val current = libraryState.value.series[seriesId] ?: return
        if (current.selectedSeasonId == seasonId && current.episodes.error == null) return
        jobs.remove("episodes:$seriesId")?.cancel()
        updateSeries(seriesId) { copy(selectedSeasonId = seasonId, episodes = PagedList()) }
        episodePage(seriesId, true)
    }

    override fun loadMoreEpisodes(seriesId: String) = episodePage(seriesId, false)

    private fun collectionPage(id: String, reset: Boolean) = loadPage(
        "collection:$id", reset, { collections[id]?.items },
        { page -> collections[id]?.let { copy(collections = collections + (id to it.copy(items = page))) } ?: this },
    ) { access, start ->
        service.browse(access, emptyList(), start, "PremiereDate", parentId = id, recursive = false)
    }

    override fun openCollection(item: LibraryItem) {
        val known = libraryState.value.collections[item.id]
        update { copy(collections = collections.with(item.id, known?.copy(collection = item) ?: CollectionState(item))) }
        if (known?.items?.loaded != true) collectionPage(item.id, true)
    }

    override fun loadMoreCollection(collectionId: String) = collectionPage(collectionId, false)

    private fun updateDetail(id: String, change: DetailState.() -> DetailState) = update {
        details[id]?.let { copy(details = details + (id to it.change())) } ?: this
    }

    override fun openDetail(itemId: String, audioIndex: Int?, burnSubtitleIndex: Int?, audioFormat: AudioFormat?) {
        if (access == null) return
        val known = libraryState.value.details[itemId]
        update {
            copy(details = details.with(itemId, known?.copy(loading = true, error = null) ?: DetailState(itemId)))
        }
        inAccount("detail:$itemId") { access ->
            try {
                val item = service.item(access, itemId)
                replace(item)
                updateDetail(itemId) { copy(item = item) }
                // A series or a collection has no file of its own.
                if (item.type == ItemType.Movie || item.type == ItemType.Episode || item.type == ItemType.Other) {
                    val preferences = settingsStore.current
                    val info = service.mediaInfo(access, itemId, preferences.quality, preferences.audioLanguage,
                                                 audioIndex, burnSubtitleIndex,
                                                 audioFormat ?: preferences.audioFormat)
                    updateDetail(itemId) { copy(info = info, loading = false) }
                } else {
                    updateDetail(itemId) { copy(loading = false) }
                }
                if (item.type != ItemType.BoxSet && item.type != ItemType.Season &&
                    libraryState.value.details[itemId]?.similar.isNullOrEmpty()) {
                    // A suggestion row is a convenience: the page stands without it.
                    val similar = try { service.similar(access, item.seriesId.ifEmpty { item.id }) }
                        catch (e: CoreException) { emptyList() }
                    updateDetail(itemId) { copy(similar = similar) }
                }
            } catch (e: CoreException) {
                failed(e) { updateDetail(itemId) { copy(loading = false, error = it) } }
            }
        }
    }

    // Watched and favorite

    private fun replace(item: LibraryItem) = update { mapItems { if (it.id == item.id) item else it } }

    private fun patch(id: String, change: LibraryItem.() -> LibraryItem) =
        update { mapItems { if (it.id == id) it.change() else it } }

    override fun setFavorite(item: LibraryItem, favorite: Boolean) =
        setState(item, favorite, null, { copy(favorite = favorite) }, { copy(favorite = item.favorite) })

    override fun setPlayed(item: LibraryItem, played: Boolean) = setState(
        item, null, played, { copy(played = played, positionSeconds = 0.0) },
        { copy(played = item.played, positionSeconds = item.positionSeconds) },
    )

    private fun setState(item: LibraryItem, favorite: Boolean?, played: Boolean?,
                         apply: LibraryItem.() -> LibraryItem, revert: LibraryItem.() -> LibraryItem) {
        if (access == null) return
        patch(item.id, apply)
        inAccount { access ->
            try {
                stateWrites.withLock { service.setState(access, item.id, favorite, played) }
                tell(Notice.LibraryUpdated)
                if (played != null) {
                    refreshHome()
                    item.seriesId.takeIf { it in libraryState.value.series }?.let { id ->
                        val next = service.nextUp(access, id)
                        updateSeries(id) { copy(nextUp = next) }
                    }
                    // A whole series marked at once: its listed episodes changed with it.
                    if (item.type == ItemType.Series && item.id in libraryState.value.series) {
                        val next = service.nextUp(access, item.id)
                        updateSeries(item.id) { copy(nextUp = next) }
                        episodePage(item.id, true)
                    }
                }
            } catch (e: CoreException) {
                patch(item.id, revert)
                failed(e) { tell(Notice.Failed(Action.Update, it)) }
            }
        }
    }

    // Playback

    private fun visibleScope(): String? = access?.scope

    override fun play(item: LibraryItem, quality: StreamQuality?, audioIndex: Int?, subtitleIndex: Int?,
                      startOver: Boolean, rememberQuality: Boolean, audioFormat: AudioFormat?) {
        val logicalId = UUID.randomUUID().toString()
        // A downloaded copy plays as it is, so a choice about the stream skips it.
        val asIs = quality == null && audioIndex == null && subtitleIndex == null && audioFormat == null
        if (asIs) {
            offline.plan(visibleScope(), item.id, startOver, logicalId)?.let {
                playState.value = it
                return
            }
        }
        if (access == null) {
            tell(Notice.Failed(Action.Playback, CoreError("not_signed_in", "Sign in to play this title.")))
            return
        }
        if (rememberQuality) quality?.let { chosen -> settingsStore.update { copy(quality = chosen) } }
        update { copy(preparingItemId = item.id) }
        tell(Notice.Preparing(Action.Playback))
        inAccount("play") { access ->
            try {
                val target = playable(access, item)
                    ?: throw CoreException("nothing_to_play", "There is nothing to play here.")
                val downloaded = if (asIs) offline.plan(access.scope, target.id, startOver, logicalId) else null
                playState.value = downloaded ?: streamPlan(access, target, audioIndex, subtitleIndex, startOver, logicalId,
                                                           quality ?: settingsStore.current.quality, audioFormat)
            } catch (e: CoreException) {
                failed(e) { tell(Notice.Failed(Action.Playback, it)) }
            } finally {
                update { copy(preparingItemId = null) }
            }
        }
    }

    /** The episode a series or season stands for; anything else is itself. */
    private suspend fun playable(access: Access, item: LibraryItem): LibraryItem? = when (item.type) {
        ItemType.Series -> service.nextUp(access, item.id)
            ?: service.episodes(access, item.id, null, 0).items.firstOrNull()
        ItemType.Season -> service.episodes(access, item.seriesId, item.id, 0).items
            .let { episodes -> episodes.firstOrNull { !it.played } ?: episodes.firstOrNull() }
        else -> item
    }

    private suspend fun streamPlan(access: Access, item: LibraryItem, audioIndex: Int?, subtitleIndex: Int?,
                                   startOver: Boolean, logicalId: String, quality: StreamQuality,
                                   audioFormat: AudioFormat?): PlaybackPlan {
        val preferences = settingsStore.current
        val request = StreamRequest(quality, audioIndex, preferences.audioLanguage, subtitleIndex,
                                    if (startOver) 0.0 else null, audioFormat ?: preferences.audioFormat)
        val reply = service.playback(access, item.id, request)
        // Skip segments are a convenience: a server without them still plays.
        val segments = try { service.segments(access, item.id) } catch (e: CoreException) { JsonArray(emptyList()) }
        val tracks = reply.objects("subtitles").map(SubtitleTrack::from)
        val burned = subtitleIndex?.takeIf { wanted -> tracks.any { it.index == wanted && it.burnIn } }
        val json = JsonObject(reply + buildJsonObject {
            put("server", access.account.server)
            put("userID", access.account.userId)
            put("itemID", item.id)
            put("logicalID", logicalId)
            put("name", title(item, reply.string("name")))
            put("segments", segments)
            put("autoQuality", quality == StreamQuality.Auto)
            put("audioLanguage", preferences.audioLanguage)
            put("subtitleLanguage", preferences.subtitleLanguage)
            burned?.let { put("burnSubtitleIndex", it) }
            // A track the person picked stays; a preselected one the planner may better.
            put("audioChosen", audioIndex != null)
        })
        return PlaybackPlan.from(json, title(item, reply.string("name")))
    }

    private fun title(item: LibraryItem, fallback: String?): String =
        if (item.type == ItemType.Episode && item.seriesName.isNotEmpty()) {
            "${item.seriesName} · S${item.seasonNumber}E${item.episodeNumber} · ${item.name}"
        } else fallback ?: item.name

    override fun playRequestHandled() {
        playState.value = null
    }

    override fun chooseSubtitle(plan: PlaybackPlan, index: Int): String {
        // A burned track is the choice, though no text track is drawn with it.
        val burned = plan.json.int("burnSubtitleIndex")
        val chosen = burned ?: index
        // Only a real choice is remembered: a title with no text tracks says nothing about the language wanted.
        if (burned != null || plan.subtitles.any { it.playable }) {
            val language = plan.subtitles.firstOrNull { it.index == chosen }?.language
            if (chosen < 0) settingsStore.update { copy(subtitleLanguage = "off") }
            else if (!language.isNullOrEmpty()) settingsStore.update { copy(subtitleLanguage = language) }
        }
        return plan.sessionJson(index)
    }

    override suspend fun transcodingInfo(): TranscodingInfo? {
        val current = access ?: return null
        return try { service.transcodingInfo(current) } catch (e: CoreException) { null }
    }

    /** Signs in from a file in a debug build and plays the first match. */
    fun playByName(name: String, startOver: Boolean) {
        inAccount("play-name") { access ->
            try {
                val found = service.browse(access, listOf(ItemType.Movie, ItemType.Episode), 0, term = name)
                found.items.firstOrNull { it.name == name }?.let { play(it, startOver = startOver) }
            } catch (e: CoreException) {
                failed(e) { tell(Notice.Failed(Action.Playback, it)) }
            }
        }
    }

    // Downloads

    override fun download(item: LibraryItem) {
        if (access == null) {
            tell(Notice.Failed(Action.Download, CoreError("not_signed_in", "Sign in to download.")))
            return
        }
        update { copy(preparingItemId = item.id) }
        tell(Notice.Preparing(Action.Download))
        // Its own job: asking for a second title mustn't drop the first.
        inAccount("download:${item.id}") { access ->
            try {
                val preferences = settingsStore.current
                val playback = service.playback(access, item.id,
                    StreamRequest(StreamQuality.Original, audioLanguage = preferences.audioLanguage))
                val segments = try { service.segments(access, item.id) } catch (e: CoreException) { null }
                val target = service.downloadTarget(access, item.id)
                val record = offline.add(access, item, playback, segments, target, now())
                tell(Notice.DownloadQueued)
                refreshDownloads()
                update { copy(preparingItemId = null) }
                keepExtras(access, record)
            } catch (e: CoreException) {
                failed(e) { tell(Notice.Failed(Action.Download, it)) }
            } catch (e: IOException) {
                tell(Notice.Failed(Action.Download, CoreError("storage", "The download could not be saved.")))
            } catch (e: RuntimeException) {
                // DownloadManager refuses some addresses and destinations.
                tell(Notice.Failed(Action.Download, CoreError("storage", "The download could not be started.")))
                if (e is CancellationException) throw e
            } finally {
                update { if (preparingItemId == item.id) copy(preparingItemId = null) else this }
            }
        }
    }

    /** Subtitles and a poster, so a download is complete without the server. */
    private suspend fun keepExtras(access: Access, record: OfflineRecord) {
        val sourceId = record.plan.string("sourceID") ?: return
        for (track in record.subtitles) {
            try {
                val text = service.subtitleFile(access, record.item.id, sourceId, track.index)
                offline.saveSubtitle(access.scope, record.item.id, track.index, text)
            } catch (e: CoreException) {
                // The title still downloads; that track is left out offline.
            } catch (e: IOException) {
            }
        }
        artwork(record.item, ArtworkKind.Poster, 480)?.let { request ->
            image(request)?.let {
                try { offline.savePoster(access.scope, record.item.id, it) } catch (e: IOException) { }
            }
        }
        refreshDownloads()
    }

    override fun removeDownload(entry: DownloadEntry) {
        offline.remove(entry.scope, entry.item.id)
        tell(Notice.DownloadRemoved)
        refreshDownloads()
    }

    override fun retryDownload(entry: DownloadEntry) {
        if (access?.scope != entry.scope) {
            tell(Notice.Failed(Action.Download, CoreError("not_signed_in", "Sign in to the account that downloaded this.")))
            return
        }
        download(entry.item)
    }

    /** With no account at all, every download is listed: they are on this headset to be watched. */
    override fun refreshDownloads() {
        downloadState.value = offline.entries(visibleScope())
        val moving = downloadState.value.any {
            it.status == DownloadStatus.Queued || it.status == DownloadStatus.Running
        }
        if (moving && polling?.isActive != true) {
            polling = scope.launch {
                do {
                    delay(1000)
                    downloadState.value = offline.entries(visibleScope())
                } while (downloadState.value.any {
                        it.status == DownloadStatus.Queued || it.status == DownloadStatus.Running
                    })
            }
        }
    }

    /** Sends positions watched offline. */
    private suspend fun syncOffline() {
        val current = access ?: return
        try {
            syncing.withLock {
                offline.sync(current.scope) { itemId, progress -> service.offlineProgress(current, itemId, progress) }
            }
        } catch (e: CoreException) {
            failed(e) { }
        }
    }

    override fun offlineProgress(scope: String, itemId: String, seconds: Double, durationSeconds: Double,
                                 ended: Boolean) {
        val item = offline.recordProgress(scope, itemId, seconds, durationSeconds, ended, now()) ?: return
        patch(itemId) { copy(positionSeconds = item.positionSeconds, played = item.played) }
        refreshDownloads()
        if (authState.value is AuthState.SignedIn) inAccount("sync") { syncOffline() }
    }

    override fun stopped(itemId: String, userId: String) {
        if (access?.account?.userId != userId) return
        inAccount("after-play") { access ->
            // The report has just been sent; give the server a moment to take it in.
            delay(800)
            try {
                val item = service.item(access, itemId)
                replace(item)
                refreshHome()
                item.seriesId.takeIf { it in libraryState.value.series }?.let { id ->
                    val next = service.nextUp(access, id)
                    updateSeries(id) { copy(nextUp = next) }
                }
            } catch (e: CoreException) {
                failed(e) { }
            }
        }
    }

    // Artwork

    override fun artwork(item: LibraryItem, kind: ArtworkKind, maxWidth: Int): ArtworkRequest? {
        if (kind == ArtworkKind.Poster) {
            val saved = downloadState.value.firstOrNull { it.item.id == item.id }?.posterPath
            if (saved != null && File(saved).isFile) return ArtworkRequest("file:$saved", localPath = saved)
        }
        val current = access ?: return null
        val image = when {
            kind == ArtworkKind.Backdrop -> item.backdropTag?.let { Triple(item.id, "Backdrop", it) }
            item.imageTag != null -> Triple(item.id, "Primary", item.imageTag)
            item.seriesId.isNotEmpty() && item.seriesImageTag != null ->
                Triple(item.seriesId, "Primary", item.seriesImageTag)
            item.hasPoster -> Triple(item.id, "Primary", "")
            else -> null
        } ?: return null
        val (id, type, tag) = image
        val url = "${current.account.server}/Items/$id/Images/$type?maxWidth=$maxWidth" +
            if (tag.isEmpty()) "" else "&tag=${URLEncoder.encode(tag, "UTF-8")}"
        return ArtworkRequest("${current.scope}:$id:$type:$tag:$maxWidth", url, current.authorization)
    }

    override suspend fun image(request: ArtworkRequest): ByteArray? {
        request.localPath?.let { path ->
            return try { File(path).readBytes() } catch (e: IOException) { null }
        }
        return request.url?.let { fetch(it, request.authorization) }
    }
}

/** A server address as typed, or null when it can't be one. */
fun serverAddress(text: String): String? {
    val trimmed = text.trim().trimEnd('/')
    val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
    return trimmed.takeIf {
        uri.scheme?.lowercase() in listOf("http", "https") && !uri.host.isNullOrEmpty() &&
            uri.userInfo == null && uri.query == null && uri.fragment == null
    }
}
