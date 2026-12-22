package com.illixion.convolution.ui.pictures

import com.illixion.convolution.data.*
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.NavState
import com.illixion.convolution.ui.contracts.Page
import org.junit.Assert.*
import org.junit.Test

class PicturesLogicTest {
    @Test fun everyOrderIsOfferedOnceWithItsNaturalDirectionFirst() {
        assertEquals(SORT_CHOICES.size, SORT_CHOICES.toSet().size)
        assertEquals(SortChoice(StashSort.Added, true), SORT_CHOICES.first())
        assertEquals(false, SORT_CHOICES.first { it.sort == StashSort.Title }.descending)
        // Random pages would repeat pictures: the server has no seed to hold them in place.
        assertTrue(SORT_CHOICES.none { it.sort == StashSort.Random })
    }

    @Test fun failuresAreToldApart() {
        fun of(code: String) = loadFailure(CoreError(code, ""))
        assertEquals(LoadFailure.Unreachable, of("network"))
        assertEquals(LoadFailure.Unreachable, of("timeout"))
        assertEquals(LoadFailure.Refused, of("http_401"))
        assertEquals(LoadFailure.Refused, of("http_403"))
        assertEquals(LoadFailure.Other, of("http_500"))
        assertEquals(LoadFailure.Other, of("bad_response"))
    }

    @Test fun aPictureWithNoSizeIsSquare() {
        fun picture(width: Int, height: Int) = StashPicture("1", "", width, height, "", "", "")
        assertEquals(1.5f, picture(300, 200).aspect(), 0f)
        assertEquals(1f, picture(0, 0).aspect(), 0f)
        assertEquals(1f, picture(300, 0).aspect(), 0f)
    }

    @Test fun theSearchBoxFitsNarrowAndWideHeaders() {
        assertEquals(160f, searchFieldWidth(560f), 0f)
        assertEquals(280f, searchFieldWidth(720f), 0f)
        assertEquals(320f, searchFieldWidth(1400f), 0f)
    }

    @Test fun aViewerStartedInAi3dSurvivesRecreation() {
        val state = NavState.initial(Destination.Pictures).push(Page.Viewer(StashQuery(), "7", ai3d = true))
        assertEquals(state, NavState.decode(state.encode()))
        val plain = NavState.initial(Destination.Pictures).push(Page.Viewer(StashQuery(), "7"))
        assertEquals(false, (NavState.decode(plain.encode())!!.top.page as Page.Viewer).ai3d)
    }

    @Test fun theSortIsRemembered() {
        val values = HashMap<String, String>()
        val store = object : KeyValueStore {
            override fun get(key: String) = values[key]
            override fun put(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
            override fun keys() = values.keys.toSet()
        }
        SettingsRepository(store).update { copy(stashSort = StashSort.Title, stashSortDescending = false) }
        val read = SettingsRepository(store).current
        assertEquals(StashSort.Title, read.stashSort)
        assertEquals(false, read.stashSortDescending)
    }
}
