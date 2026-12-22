package com.illixion.convolution.ui.ondevice

import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.ItemType

/** The type chips: everything, or one kind of thing. */
enum class DownloadKind { All, Movies, Episodes, Videos }

enum class DownloadSort { Recent, Title, Size }

fun kindOf(entry: DownloadEntry): DownloadKind = when (entry.item.type) {
    ItemType.Movie -> DownloadKind.Movies
    ItemType.Episode -> DownloadKind.Episodes
    else -> DownloadKind.Videos
}

/** "All", then only the kinds there is something of. */
fun kindsIn(entries: List<DownloadEntry>): List<DownloadKind> {
    val present = entries.mapTo(HashSet(), ::kindOf)
    return listOf(DownloadKind.All) + DownloadKind.entries.filter { it in present }
}

/** The title, series or episode name matching [query], of one [kind], in [sort]'s order. */
fun selectDownloads(entries: List<DownloadEntry>, query: String, kind: DownloadKind, sort: DownloadSort):
    List<DownloadEntry> {
    val wanted = query.trim()
    val shown = entries.filter {
        (kind == DownloadKind.All || kindOf(it) == kind) &&
            (wanted.isEmpty() || it.item.name.contains(wanted, ignoreCase = true) ||
                it.item.seriesName.contains(wanted, ignoreCase = true))
    }
    return when (sort) {
        DownloadSort.Recent -> shown.sortedByDescending { it.addedAt }
        DownloadSort.Title -> shown.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.item.name })
        DownloadSort.Size -> shown.sortedByDescending { maxOf(it.totalBytes, it.bytesDownloaded) }
    }
}

/** What the downloads take up now, including what an unfinished one has fetched. */
fun spaceUsed(entries: List<DownloadEntry>): Long = entries.sumOf { it.bytesDownloaded.coerceAtLeast(0) }
