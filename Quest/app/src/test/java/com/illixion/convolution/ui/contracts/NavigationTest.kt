package com.illixion.convolution.ui.contracts

import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.StashQuery
import com.illixion.convolution.data.StashSort
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NavigationTest {
    private val start = NavState.initial()

    @Test fun beginsAtTheLibraryRoot() {
        assertEquals(Destination.Library, start.current)
        assertEquals(Page.Root(Destination.Library), start.top.page)
        assertFalse(start.canGoBack)
    }

    @Test fun backPopsAndStopsAtTheRoot() {
        val pushed = start.push(Page.Detail("a"))
        assertTrue(pushed.canGoBack)
        val popped = pushed.pop()
        assertEquals(Page.Root(Destination.Library), popped.top.page)
        assertEquals(popped, popped.pop())
    }

    @Test fun eachDestinationKeepsItsOwnStack() {
        val state = start.push(Page.Detail("a")).select(Destination.Pictures).push(Page.StashSetup)
        assertEquals(Page.StashSetup, state.top.page)
        val back = state.select(Destination.Library)
        assertEquals(Page.Detail("a"), back.top.page)
        assertEquals(Page.StashSetup, back.select(Destination.Pictures).top.page)
    }

    @Test fun choosingTheCurrentDestinationReturnsToItsRoot() {
        val state = start.push(Page.Browse()).push(Page.Detail("a")).select(Destination.Library)
        assertEquals(1, state.stack.size)
    }

    @Test fun aSecondTapDoesNotStackThePageTwice() {
        val state = start.push(Page.Detail("a")).push(Page.Detail("a"))
        assertEquals(2, state.stack.size)
    }

    @Test fun pushingARootSwitchesDestination() {
        val state = start.push(Page.Root(Destination.Settings))
        assertEquals(Destination.Settings, state.current)
        assertFalse(state.canGoBack)
    }

    @Test fun twoVisitsToOneTitleHaveDifferentIds() {
        val first = start.push(Page.Detail("a"))
        val again = first.pop().push(Page.Detail("a"))
        assertNotEquals(first.top.id, again.top.id)
        assertEquals(2, again.ids.size)
    }

    @Test fun survivesBeingSaved() {
        val pages = listOf(
            Page.Browse("search"), Page.Detail("d"), Page.Series("s"), Page.Collection("c"),
            Page.AlbumPictures("7", "Summer \"2024\""),
            Page.Viewer(StashQuery("cat", "7", StashSort.entries.last(), false), "42", true),
            Page.Viewer(StashQuery(), "43", ai3d = true),
            Page.SettingsSection("about"), Page.StashSetup, Page.DeviceSetup, Page.ComponentGallery,
        )
        val state = pages.fold(start.select(Destination.Albums)) { built, page -> built.push(page) }
        assertEquals(state, NavState.decode(state.encode()))
    }

    @Test fun refusesWhatItCannotRead() {
        assertNull(NavState.decode("not json"))
        assertNull(NavState.decode("{}"))
        assertNull(NavState.decode(start.encode().replace("\"Library\"", "\"Gone\"")))
    }

    @Test fun aLibraryItemOpensItsOwnKindOfPage() {
        fun item(type: ItemType, seriesId: String = "") =
            LibraryItem(id = "1", name = "n", type = type, seriesId = seriesId)
        assertEquals(Page.Series("1"), pageFor(item(ItemType.Series)))
        assertEquals(Page.Series("9"), pageFor(item(ItemType.Season, "9")))
        assertEquals(Page.Collection("1"), pageFor(item(ItemType.BoxSet)))
        assertEquals(Page.Detail("1"), pageFor(item(ItemType.Movie)))
    }
}
