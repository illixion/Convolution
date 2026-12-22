package com.illixion.convolution.data

import kotlinx.serialization.json.*

/** Immutable snapshots the UI draws. Nothing here names Android or Compose. */

data class Account(val server: String, val userId: String, val userName: String = "")

enum class ItemType {
    Movie, Episode, Series, Season, BoxSet, Other;

    companion object {
        fun of(name: String?) = entries.firstOrNull { it.name == name } ?: Other
    }
}

data class LibraryItem(
    val id: String,
    val name: String,
    val type: ItemType,
    val overview: String = "",
    val year: Int = 0,
    val dateCreated: String = "",
    val seriesName: String = "",
    val seriesId: String = "",
    val seasonId: String = "",
    /** A season's own number, or the season an episode is in. */
    val seasonNumber: Int = 0,
    val episodeNumber: Int = 0,
    val positionSeconds: Double = 0.0,
    val durationSeconds: Double = 0.0,
    val played: Boolean = false,
    val favorite: Boolean = false,
    val lastPlayed: String = "",
    val canDownload: Boolean = false,
    val parentId: String = "",
    /** Jellyfin's Video3DFormat, or "Mono". */
    val stereo: String = "Mono",
    val hasPoster: Boolean = false,
    val imageTag: String? = null,
    val seriesImageTag: String? = null,
    val backdropTag: String? = null,
    val communityRating: Double? = null,
    val officialRating: String? = null,
    val childCount: Int = 0,
    val unplayedCount: Int = 0,
    val genres: List<String> = emptyList(),
) {
    /** Where Resume starts, or null when the title starts from the beginning. */
    val resumeSeconds: Double? get() = positionSeconds.takeIf { !played && it >= 1 }

    /** The core's item shape, which downloads are also saved in. */
    fun toJson(): JsonObject = buildJsonObject {
        put("id", id); put("name", name); put("type", type.name); put("overview", overview); put("year", year)
        put("dateCreated", dateCreated); put("series", seriesName); put("seriesID", seriesId)
        put("seasonID", seasonId); put("season", seasonNumber); put("episode", episodeNumber)
        put("position", positionSeconds); put("duration", durationSeconds); put("played", played)
        put("favorite", favorite); put("lastPlayed", lastPlayed); put("canDownload", canDownload)
        put("parentID", parentId); put("stereo", stereo); put("hasPoster", hasPoster)
        imageTag?.let { put("imageTag", it) }
        seriesImageTag?.let { put("seriesImageTag", it) }
        backdropTag?.let { put("backdropTag", it) }
        communityRating?.let { put("communityRating", it) }
        officialRating?.let { put("officialRating", it) }
        put("childCount", childCount); put("unplayedCount", unplayedCount)
        putJsonArray("genres") { genres.forEach { add(it) } }
    }

    companion object {
        fun from(json: JsonObject) = LibraryItem(
            id = json.string("id").orEmpty(),
            name = json.string("name").orEmpty(),
            type = ItemType.of(json.string("type")),
            overview = json.string("overview").orEmpty(),
            year = json.int("year") ?: 0,
            dateCreated = json.string("dateCreated").orEmpty(),
            seriesName = json.string("series").orEmpty(),
            seriesId = json.string("seriesID").orEmpty(),
            seasonId = json.string("seasonID").orEmpty(),
            seasonNumber = json.int("season") ?: 0,
            episodeNumber = json.int("episode") ?: 0,
            positionSeconds = json.double("position") ?: 0.0,
            durationSeconds = json.double("duration") ?: 0.0,
            played = json.bool("played") ?: false,
            favorite = json.bool("favorite") ?: false,
            lastPlayed = json.string("lastPlayed").orEmpty(),
            canDownload = json.bool("canDownload") ?: false,
            parentId = json.string("parentID").orEmpty(),
            stereo = json.string("stereo") ?: "Mono",
            hasPoster = json.bool("hasPoster") ?: false,
            imageTag = json.string("imageTag"),
            seriesImageTag = json.string("seriesImageTag"),
            backdropTag = json.string("backdropTag"),
            communityRating = json.double("communityRating"),
            officialRating = json.string("officialRating"),
            childCount = json.int("childCount") ?: 0,
            unplayedCount = json.int("unplayedCount") ?: 0,
            genres = (json["genres"] as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }.orEmpty(),
        )
    }
}

internal fun JsonObject.items(key: String = "items") = objects(key).map(LibraryItem::from)

/** A Home row. [id] is stable ("continue", "up-next", "recent-movies", "recent-shows"); [title] is English. */
data class Shelf(val id: String, val title: String, val items: List<LibraryItem>)

data class CoreError(val code: String, val message: String)

internal fun CoreException.toError() = CoreError(code, message ?: code)

data class PagedList(
    val items: List<LibraryItem> = emptyList(),
    val total: Int = 0,
    /** Where the next page starts; null once everything is here. */
    val nextStartIndex: Int? = 0,
    val loading: Boolean = false,
    val loaded: Boolean = false,
    val error: CoreError? = null,
) {
    val canLoadMore: Boolean get() = loaded && nextStartIndex != null && !loading
}

/** The type-specific lists. */
enum class Catalog(val type: ItemType, val sortBy: String, private val also: List<ItemType> = emptyList()) {
    Movies(ItemType.Movie, "SortName"),
    Series(ItemType.Series, "SortName"),
    Collections(ItemType.BoxSet, "SortName"),
    Episodes(ItemType.Episode, "SeriesSortName,ParentIndexNumber,IndexNumber"),
    /** Movies and shows together: Browse's "All". */
    All(ItemType.Movie, "SortName", listOf(ItemType.Series));

    /** Every item type the list holds. */
    val types: List<ItemType> get() = listOf(type) + also
}

/** An order the person chose for a catalog: newest and best first, names A to Z. */
enum class CatalogSort(val wire: String, val descending: Boolean) {
    Title("SortName", false),
    DateAdded("DateCreated", true),
    Year("ProductionYear", true),
    Rating("CommunityRating", true),
}

data class HomeState(
    val featured: List<LibraryItem> = emptyList(),
    val shelves: List<Shelf> = emptyList(),
    /** Some rows could not be loaded; the rest are here. */
    val incomplete: Boolean = false,
    val loading: Boolean = false,
    val loaded: Boolean = false,
    val error: CoreError? = null,
)

data class SeriesState(
    val series: LibraryItem,
    val seasons: List<LibraryItem> = emptyList(),
    val loadingSeasons: Boolean = true,
    val selectedSeasonId: String? = null,
    /** The selected season's episodes. */
    val episodes: PagedList = PagedList(),
    /** The episode the series continues with. */
    val nextUp: LibraryItem? = null,
    val error: CoreError? = null,
)

data class CollectionState(val collection: LibraryItem, val items: PagedList = PagedList())

data class SearchState(val term: String = "", val results: PagedList = PagedList())

/** One title's page: the title as the server has it now, and the file's facts. */
data class DetailState(
    val itemId: String,
    val item: LibraryItem? = null,
    val info: MediaInfo? = null,
    val loading: Boolean = true,
    val error: CoreError? = null,
    /** "More Like This"; empty until (and unless) the server has suggestions. */
    val similar: List<LibraryItem> = emptyList(),
)

data class LibraryState(
    val home: HomeState = HomeState(),
    val catalogs: Map<Catalog, PagedList> = emptyMap(),
    /** The order chosen for the browsed catalogs. */
    val sort: CatalogSort = CatalogSort.Title,
    val search: SearchState = SearchState(),
    /** Keyed by the series' id, so going back shows the one that was open. */
    val series: Map<String, SeriesState> = emptyMap(),
    val collections: Map<String, CollectionState> = emptyMap(),
    val details: Map<String, DetailState> = emptyMap(),
    /** The item playback or a download is being prepared for. */
    val preparingItemId: String? = null,
) {
    fun catalog(kind: Catalog): PagedList = catalogs[kind] ?: PagedList()

    /** The current copy of an item, wherever it is listed. */
    fun find(id: String): LibraryItem? = sequence {
        yieldAll(home.featured)
        home.shelves.forEach { yieldAll(it.items) }
        catalogs.values.forEach { yieldAll(it.items) }
        yieldAll(search.results.items)
        series.values.forEach {
            yield(it.series)
            yieldAll(it.seasons)
            yieldAll(it.episodes.items)
            it.nextUp?.let { next -> yield(next) }
        }
        collections.values.forEach {
            yield(it.collection)
            yieldAll(it.items.items)
        }
        details.values.forEach { state ->
            state.item?.let { yield(it) }
            yieldAll(state.similar)
        }
    }.firstOrNull { it.id == id }

    /** Every listed copy of every item, replaced by what [change] makes of it. */
    fun mapItems(change: (LibraryItem) -> LibraryItem): LibraryState {
        fun PagedList.mapped() = copy(items = items.map(change))
        return copy(
            home = home.copy(featured = home.featured.map(change),
                             shelves = home.shelves.map { it.copy(items = it.items.map(change)) }),
            catalogs = catalogs.mapValues { it.value.mapped() },
            search = search.copy(results = search.results.mapped()),
            series = series.mapValues { (_, state) ->
                state.copy(series = change(state.series), seasons = state.seasons.map(change),
                           episodes = state.episodes.mapped(), nextUp = state.nextUp?.let(change))
            },
            collections = collections.mapValues { (_, state) ->
                state.copy(collection = change(state.collection), items = state.items.mapped())
            },
            details = details.mapValues { (_, state) ->
                state.copy(item = state.item?.let(change), similar = state.similar.map(change))
            },
        )
    }
}

sealed interface AuthState {
    data class SignedOut(val error: CoreError? = null) : AuthState
    data class Connecting(val server: String, val restoring: Boolean) : AuthState
    data class SignedIn(val account: Account) : AuthState
    /** A saved account whose server can't be reached. Its downloads still play. */
    data class Unreachable(val account: Account, val error: CoreError) : AuthState
}

enum class Action { SignIn, Load, Search, Update, Playback, Download }

/** The last thing worth telling the person; the UI turns it into words. */
sealed interface Notice {
    data object Connected : Notice
    data object LibraryUpdated : Notice
    data class Preparing(val action: Action) : Notice
    data object DownloadQueued : Notice
    data object DownloadRemoved : Notice
    data class Failed(val action: Action, val error: CoreError) : Notice
}

enum class StreamQuality(val wire: String) {
    Auto("auto"), Original("original"), Mbps40("mbps40"), Mbps30("mbps30"), Mbps20("mbps20"),
    Mbps10("mbps10"), Mbps4("mbps4"), Mbps1_5("mbps1_5");

    companion object {
        fun of(wire: String?) = entries.firstOrNull { it.wire == wire } ?: Auto
    }
}

enum class DownloadStatus { Queued, Running, Ready, Failed }

data class DownloadEntry(
    /** The account that downloaded it. */
    val scope: String,
    val item: LibraryItem,
    val status: DownloadStatus,
    val bytesDownloaded: Long = 0,
    val totalBytes: Long = 0,
    /** Android's DownloadManager reason code, when it failed or is waiting. */
    val reason: Int = 0,
    val posterPath: String? = null,
    val subtitleCount: Int = 0,
    val addedAt: Long = 0,
    /** Why the downloaded file may not play as it is on this headset. */
    val warnings: List<ConversionReason> = emptyList(),
)

enum class ArtworkKind { Poster, Backdrop }

/** Where an image comes from: a saved file, or a server URL with its header. [key] caches it. */
data class ArtworkRequest(
    val key: String,
    val url: String? = null,
    val authorization: String? = null,
    val localPath: String? = null,
)
