package com.illixion.convolution.ui.contracts

import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.StashQuery
import com.illixion.convolution.data.StashSort
import kotlinx.serialization.json.*

/**
 * The rail's destinations, in order (the Apple tab bar's). Videos is reserved:
 * no source offers videos yet, so the rail leaves it out.
 */
enum class Destination { Pictures, Videos, Albums, Library, NowPlaying, OnDevice, Settings }

/**
 * Everything the shell can show. A destination has a [Root]; anything else is
 * pushed onto its stack. Which folder draws a page is fixed (spec §10), so a
 * screen only ever names a page here, never another screen's composable.
 */
sealed interface Page {
    data class Root(val destination: Destination) : Page

    /** Browse and search the library; [section] is Browse's own name for a segment. Owner A. */
    data class Browse(val section: String? = null) : Page

    /** A movie, episode or video. Owner B. */
    data class Detail(val itemId: String) : Page

    /** Owner B. */
    data class Series(val seriesId: String) : Page

    /** A collection of titles. Owner B. */
    data class Collection(val collectionId: String) : Page

    /** An album's pictures. Owner C. */
    data class AlbumPictures(val albumId: String, val title: String) : Page

    /** The viewer, and the slideshow, over what [query] finds. Owner D. */
    data class Viewer(
        val query: StashQuery,
        val pictureId: String? = null,
        val slideshow: Boolean = false,
        /** Starts in AI 3D, where the headset can at once. */
        val ai3d: Boolean = false,
    ) : Page

    /** One Settings section, where the section list and it don't fit side by side. Owner F. */
    data class SettingsSection(val section: String) : Page

    /** Owner F. */
    data object StashSetup : Page

    /** Receiving settings from another device. Owner F. */
    data object DeviceSetup : Page

    /** Every shared component, in debug builds. Shell. */
    data object ComponentGallery : Page
}

/** Pages drawn over the whole window, without the rail and the mini player. */
val Page.coversWindow: Boolean get() = this is Page.Viewer || this == Page.DeviceSetup

/** The page a library item opens. */
fun pageFor(item: LibraryItem): Page = when (item.type) {
    ItemType.Series -> Page.Series(item.id)
    ItemType.Season -> Page.Series(item.seriesId.ifEmpty { item.id })
    ItemType.BoxSet -> Page.Collection(item.id)
    else -> Page.Detail(item.id)
}

/** A page on a stack. [id] is unique, so two visits to one title keep their own state. */
data class NavEntry(val id: Long, val page: Page)

/**
 * The back stacks, one per destination. Immutable and free of Android and
 * Compose, so it can be tested and saved.
 */
data class NavState(
    val current: Destination,
    val stacks: Map<Destination, List<NavEntry>>,
    private val nextId: Long,
) {
    val stack: List<NavEntry> get() = stacks[current] ?: listOf(rootEntry(current))
    val top: NavEntry get() = stack.last()
    /** False at a destination's root: system Back then leaves the app. */
    val canGoBack: Boolean get() = stack.size > 1
    /** Every page still on some stack. */
    val ids: Set<Long> get() = stacks.values.flatten().mapTo(HashSet()) { it.id }

    fun push(page: Page): NavState = when {
        page is Page.Root -> select(page.destination)
        // A second tap while the first is still settling.
        top.page == page -> this
        else -> copy(stacks = stacks + (current to stack + NavEntry(nextId, page)), nextId = nextId + 1)
    }

    fun pop(): NavState = if (canGoBack) copy(stacks = stacks + (current to stack.dropLast(1))) else this

    /** Choosing the current destination again returns to its root. */
    fun select(destination: Destination): NavState = when {
        destination == current -> popToRoot(destination)
        destination in stacks -> copy(current = destination)
        else -> copy(current = destination, stacks = stacks + (destination to listOf(rootEntry(destination))))
    }

    fun popToRoot(destination: Destination = current): NavState =
        copy(stacks = stacks + (destination to listOf(rootEntry(destination))))

    fun encode(): String = buildJsonObject {
        put("current", current.name)
        put("nextId", nextId)
        putJsonObject("stacks") {
            stacks.forEach { (destination, entries) ->
                putJsonArray(destination.name) {
                    entries.forEach { entry -> addJsonObject { put("id", entry.id); put("page", entry.page.toJson()) } }
                }
            }
        }
    }.toString()

    companion object {
        private fun rootEntry(destination: Destination) =
            NavEntry(destination.ordinal.toLong(), Page.Root(destination))

        fun initial(start: Destination = Destination.Library) =
            NavState(start, mapOf(start to listOf(rootEntry(start))), Destination.entries.size.toLong())

        /** Null when [text] isn't a saved state this build understands. */
        fun decode(text: String): NavState? = try {
            val json = Json.parseToJsonElement(text).jsonObject
            val stacks = json.getValue("stacks").jsonObject.map { (name, entries) ->
                Destination.valueOf(name) to entries.jsonArray.map {
                    NavEntry(it.jsonObject.getValue("id").jsonPrimitive.long,
                        pageFrom(it.jsonObject.getValue("page").jsonObject))
                }
            }.toMap()
            val current = Destination.valueOf(json.getValue("current").jsonPrimitive.content)
            NavState(current, stacks, json.getValue("nextId").jsonPrimitive.long)
                .takeIf { state -> state.stacks.values.all { it.isNotEmpty() } }
        } catch (_: IllegalArgumentException) {
            null
        } catch (_: NoSuchElementException) {
            null
        }
    }
}

private fun Page.toJson(): JsonObject = buildJsonObject {
    fun type(name: String) = put("type", name)
    when (val page = this@toJson) {
        is Page.Root -> { type("root"); put("destination", page.destination.name) }
        is Page.Browse -> { type("browse"); page.section?.let { put("section", it) } }
        is Page.Detail -> { type("detail"); put("id", page.itemId) }
        is Page.Series -> { type("series"); put("id", page.seriesId) }
        is Page.Collection -> { type("collection"); put("id", page.collectionId) }
        is Page.AlbumPictures -> { type("album"); put("id", page.albumId); put("title", page.title) }
        is Page.Viewer -> {
            type("viewer")
            put("term", page.query.term)
            page.query.albumId?.let { put("albumId", it) }
            put("sort", page.query.sort.name)
            put("descending", page.query.descending)
            page.pictureId?.let { put("pictureId", it) }
            put("slideshow", page.slideshow)
            put("ai3d", page.ai3d)
        }
        is Page.SettingsSection -> { type("settingsSection"); put("section", page.section) }
        Page.StashSetup -> type("stashSetup")
        Page.DeviceSetup -> type("deviceSetup")
        Page.ComponentGallery -> type("gallery")
    }
}

private fun pageFrom(json: JsonObject): Page {
    fun text(key: String) = json.getValue(key).jsonPrimitive.content
    fun optional(key: String) = (json[key] as? JsonPrimitive)?.contentOrNull
    return when (val type = text("type")) {
        "root" -> Page.Root(Destination.valueOf(text("destination")))
        "browse" -> Page.Browse(optional("section"))
        "detail" -> Page.Detail(text("id"))
        "series" -> Page.Series(text("id"))
        "collection" -> Page.Collection(text("id"))
        "album" -> Page.AlbumPictures(text("id"), text("title"))
        "viewer" -> Page.Viewer(
            StashQuery(text("term"), optional("albumId"), StashSort.valueOf(text("sort")),
                json.getValue("descending").jsonPrimitive.boolean),
            optional("pictureId"), json.getValue("slideshow").jsonPrimitive.boolean,
            (json["ai3d"] as? JsonPrimitive)?.booleanOrNull ?: false)
        "settingsSection" -> Page.SettingsSection(text("section"))
        "stashSetup" -> Page.StashSetup
        "deviceSetup" -> Page.DeviceSetup
        "gallery" -> Page.ComponentGallery
        else -> throw IllegalArgumentException("unknown page $type")
    }
}

/** The shell's navigation, as a screen uses it. */
interface Navigation {
    val state: NavState
    fun push(page: Page)
    /** False when already at a destination's root. */
    fun back(): Boolean
    fun select(destination: Destination)
    /** Drops a destination's pushed pages, e.g. those of an account that has left. */
    fun popToRoot(destination: Destination)
}
