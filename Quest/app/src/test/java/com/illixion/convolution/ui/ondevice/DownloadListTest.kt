package com.illixion.convolution.ui.ondevice

import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import org.junit.Assert.assertEquals
import org.junit.Test

class DownloadListTest {
    private fun entry(name: String, type: ItemType = ItemType.Movie, added: Long = 0, got: Long = 0, total: Long = 0,
                      series: String = "") = DownloadEntry(scope = "s",
        item = LibraryItem(name, name, type, seriesName = series),
        status = DownloadStatus.Ready, bytesDownloaded = got, totalBytes = total, addedAt = added)

    private val list = listOf(
        entry("beta", added = 1, got = 10),
        entry("Alpha", added = 2, got = 30),
        entry("Pilot", ItemType.Episode, added = 3, got = 20, series = "Harbor"),
    )

    private fun names(query: String = "", kind: DownloadKind = DownloadKind.All, sort: DownloadSort = DownloadSort.Recent) =
        selectDownloads(list, query, kind, sort).map { it.item.name }

    @Test fun theChipsNameOnlyWhatThereIs() {
        assertEquals(listOf(DownloadKind.All, DownloadKind.Movies, DownloadKind.Episodes), kindsIn(list))
        assertEquals(listOf(DownloadKind.All), kindsIn(emptyList()))
    }

    @Test fun searchMatchesATitleOrItsSeries() {
        assertEquals(listOf("Pilot"), names("harb"))
        assertEquals(listOf("Alpha"), names(" alph "))
        assertEquals(listOf("Pilot"), names(kind = DownloadKind.Episodes))
    }

    @Test fun theOrdersAreNewestByNameAndLargest() {
        assertEquals(listOf("Pilot", "Alpha", "beta"), names())
        assertEquals(listOf("Alpha", "beta", "Pilot"), names(sort = DownloadSort.Title))
        assertEquals(listOf("Alpha", "Pilot", "beta"), names(sort = DownloadSort.Size))
    }

    @Test fun theSpaceUsedCountsWhatHasArrived() {
        assertEquals(60L, spaceUsed(list))
    }
}
