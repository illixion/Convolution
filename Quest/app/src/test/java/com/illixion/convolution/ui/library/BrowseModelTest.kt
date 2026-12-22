package com.illixion.convolution.ui.library

import androidx.compose.ui.unit.dp
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.library.browse.BrowseSection
import com.illixion.convolution.ui.library.browse.ResultGroup
import com.illixion.convolution.ui.library.browse.browseSection
import com.illixion.convolution.ui.library.browse.groupResults
import com.illixion.convolution.ui.library.home.heroHeight
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BrowseModelTest {
    private fun item(id: String, type: ItemType, series: String = "", season: Int = 0, episode: Int = 0) =
        LibraryItem(id, id, type, seriesName = series, seasonNumber = season, episodeNumber = episode)

    @Test fun aPageNameChoosesItsSegmentAndAnUnknownOneOpensOnAll() {
        assertEquals(BrowseSection.Movies, browseSection("movies"))
        assertEquals(BrowseSection.Shows, browseSection("series"))
        assertEquals(BrowseSection.Collections, browseSection("collections"))
        // Episodes and search were segments once.
        listOf(null, "all", "episodes", "search").forEach { assertEquals(BrowseSection.All, browseSection(it)) }
    }

    @Test fun resultsAreFiledByKindInTheServersOrder() {
        val groups = groupResults(listOf(item("e1", ItemType.Episode), item("s", ItemType.Series),
            item("m1", ItemType.Movie), item("e2", ItemType.Episode), item("c", ItemType.BoxSet),
            item("m2", ItemType.Movie)))
        assertEquals(listOf(ResultGroup.Movies, ResultGroup.Shows, ResultGroup.Episodes, ResultGroup.Collections),
            groups.map { it.first })
        assertEquals(listOf("m1", "m2"), groups[0].second.map { it.id })
        assertEquals(listOf("e1", "e2"), groups[2].second.map { it.id })
    }

    @Test fun anEpisodeIsNamedByItsSeriesAndNumbers() {
        assertEquals("Show  ·  S1 E2", episodeLine(item("a", ItemType.Episode, "Show", 1, 2), "S1 E2"))
        assertEquals("Show", episodeLine(item("a", ItemType.Episode, "Show"), "S0 E0"))
        assertNull(episodeLine(item("a", ItemType.Episode), "S0 E0"))
    }

    @Test fun theHeroFollowsTheWidthWithinTheWindow() {
        fun height(width: Int, viewport: Int) = heroHeight(width.dp, viewport.dp).value
        assertEquals(272f, height(680, 500), 0.01f)
        assertEquals(360f, height(1400, 900), 0.01f)
        // A short window leaves room for a shelf underneath.
        assertEquals(248f, height(1000, 400), 0.01f)
        assertEquals(200f, height(300, 500), 0.01f)
    }
}
