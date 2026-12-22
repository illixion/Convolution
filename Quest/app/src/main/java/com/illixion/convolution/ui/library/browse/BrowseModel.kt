package com.illixion.convolution.ui.library.browse

import com.illixion.convolution.data.Catalog
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem

/** Browse's segments, in order. Episodes are not one: they live in their series. */
enum class BrowseSection(val catalog: Catalog) {
    All(Catalog.All),
    Movies(Catalog.Movies),
    Shows(Catalog.Series),
    Collections(Catalog.Collections),
}

/** The segment a page asks for by name; a name no segment has opens on All. */
fun browseSection(name: String?): BrowseSection = when (name) {
    "movies" -> BrowseSection.Movies
    "series", "shows" -> BrowseSection.Shows
    "collections" -> BrowseSection.Collections
    else -> BrowseSection.All
}

/** The headings search results are filed under, in order. */
enum class ResultGroup { Movies, Shows, Episodes, Collections, Videos }

private fun groupOf(item: LibraryItem) = when (item.type) {
    ItemType.Movie -> ResultGroup.Movies
    ItemType.Series, ItemType.Season -> ResultGroup.Shows
    ItemType.Episode -> ResultGroup.Episodes
    ItemType.BoxSet -> ResultGroup.Collections
    ItemType.Other -> ResultGroup.Videos
}

/** Results by kind, keeping the server's order inside each; empty kinds are left out. */
fun groupResults(items: List<LibraryItem>): List<Pair<ResultGroup, List<LibraryItem>>> {
    val groups = items.groupBy(::groupOf)
    return ResultGroup.entries.mapNotNull { group -> groups[group]?.let { group to it } }
}
