package com.illixion.convolution.ui.settings

import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SettingsLogicTest {
    @Test fun sectionsKeepTheirKeys() {
        assertEquals(SettingsSection.entries.size, SettingsSection.entries.map { it.key }.toSet().size)
        assertEquals(SettingsSection.Ai, SettingsSection.of("ai"))
        assertNull(SettingsSection.of("nothing"))
        assertNull(SettingsSection.of(null))
    }

    @Test fun aLanguageTheListLacksIsStillOffered() {
        assertEquals("eng", languageChoices("").first())
        assertEquals(languageChoices(""), languageChoices("jpn"))
        assertEquals(languageChoices(""), languageChoices("off"))
        assertEquals("swe", languageChoices("swe").last())
    }

    @Test fun theIntervalInUseIsOffered() {
        assertEquals(listOf(3, 5, 8, 10, 15, 30, 60), intervalChoices(5))
        assertEquals(listOf(3, 5, 8, 10, 15, 20, 30, 60), intervalChoices(20))
    }

    @Test fun stashFailuresAreToldApart() {
        assertEquals(StashProblem.BadAddress, stashProblem("invalid_address"))
        assertEquals(StashProblem.BadAddress, stashProblem("invalid_command"))
        assertEquals(StashProblem.Unreachable, stashProblem("network"))
        assertEquals(StashProblem.Unreachable, stashProblem("timeout"))
        assertEquals(StashProblem.Refused, stashProblem("http_401"))
        assertEquals(StashProblem.NotStash, stashProblem("http_404"))
        assertEquals(StashProblem.BadReply, stashProblem("bad_response"))
        assertEquals(StashProblem.Other, stashProblem("request_failed"))
        assertEquals("404", httpStatus("http_404"))
    }

    @Test fun downloadsAddUp() {
        val item = LibraryItem("a", "A", ItemType.Movie)
        val entries = listOf(
            DownloadEntry("s", item, DownloadStatus.Ready, bytesDownloaded = 100, totalBytes = 100),
            DownloadEntry("s", item, DownloadStatus.Running, bytesDownloaded = 40, totalBytes = 100),
            DownloadEntry("s", item, DownloadStatus.Queued, bytesDownloaded = -1),
        )
        assertEquals(140, downloadedBytes(entries))
    }
}
