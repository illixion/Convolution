package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.SeriesState
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.ErrorState
import com.illixion.convolution.ui.components.FormatBadge
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.Skeleton
import com.illixion.convolution.ui.components.Spinner
import com.illixion.convolution.ui.components.resumeFraction
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.flat
import kotlinx.collections.immutable.toPersistentList
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.dropdown.Dropdown
import metavrx.uiset.compose.dropdown.DropdownItem
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The hero, the buttons and the overview come before the seasons; then the episode rows. */
private const val ITEMS_BEFORE_EPISODES = 4

/** A series: its next episode, its seasons and their episodes. */
@Composable
fun SeriesRoute(app: AppContext, seriesId: String) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    val offline = auth !is AuthState.SignedIn
    val series = state.series[seriesId]
    val detail = state.details[seriesId]
    // An episode's "Go to series" knows no more than the series' name; its own page fetches the rest.
    val shown = series?.series?.takeIf { it.name.isNotEmpty() } ?: detail?.item ?: state.find(seriesId)

    LaunchedEffect(seriesId, offline) { if (!offline) app.library.openDetail(seriesId) }
    // Each visit refreshes the episodes, so progress from watching is current.
    LaunchedEffect(seriesId, offline, shown != null) { if (!offline) shown?.let { app.library.openSeries(it) } }

    if (shown == null) {
        TitlePage("", "detail-screen", onBack = { app.navigation.back() }) {
            item {
                val below = Modifier.padding(start = Layout.gutter, end = Layout.gutter, top = 72.dp)
                if (detail?.error == null && !offline) LoadingSkeleton(below)
                else ErrorState(stringResource(R.string.detail_load_failed), stringResource(R.string.common_try_again),
                    { if (offline) app.library.reconnect() else app.library.openDetail(seriesId) }, below)
            }
        }
        return
    }

    val listState = rememberLazyListState()
    var positioned by rememberSaveable(seriesId) { mutableStateOf(false) }
    val episodes = series?.episodes
    // Opens at Up Next, once; after that the list stays where it was left.
    LaunchedEffect(episodes?.loaded, series?.nextUp?.id) {
        if (!positioned && episodes?.loaded == true) {
            upNextIndex(episodes.items, series?.nextUp)?.let { listState.scrollToItem(ITEMS_BEFORE_EPISODES + it) }
            positioned = true
        }
    }

    val busy = state.preparingItemId != null
    val ready = downloads.filter { it.status == DownloadStatus.Ready }.map { it.item.id }.toSet()
    TitlePage(shown.name, "detail-screen", onBack = { app.navigation.back() }, state = listState) {
        item("hero") {
            Hero(app.library, shown, shown, shown.name, seriesFacts(shown, series), emptyList())
        }
        item("actions") {
            ActionRow {
                series?.let { seriesPlayTarget(it) }?.let { target ->
                    val label = episodeLabel(target)
                    val resume = target.resumeSeconds != null
                    ActionButton(
                        if (label == null) stringResource(R.string.detail_play)
                        else stringResource(if (resume) R.string.detail_resume_episode else R.string.detail_play_episode,
                            label),
                        Icons.Regular.Play, "detail-play", { app.play(target) }, primary = true,
                        enabled = !busy && (!offline || target.id in ready))
                }
                if (!offline) MarkButtons(app.library, shown)
            }
        }
        item("overview") { Overview(shown.overview) }
        item("seasons") { SeasonSelector(app.library, seriesId, series, offline) }
        episodeRows(app, seriesId, series, ready, busy, offline)
        item("similar") { MoreLikeThis(app, detail?.similar.orEmpty().filter { it.id != shown.id }) }
        item("about") { About(shown) }
    }
}

@Composable
private fun seriesFacts(item: LibraryItem, series: SeriesState?): String {
    val count = series?.seasons?.count { it.seasonNumber > 0 } ?: 0
    val seasons = when {
        count <= 0 -> null
        count == 1 -> stringResource(R.string.detail_season_count_one)
        else -> stringResource(R.string.detail_season_count, count.toString())
    }
    return listOfNotNull(titleFacts(item).takeIf { it.isNotEmpty() }, seasons).joinToString("  ·  ")
}

/** Seasons side by side, or a dropdown above six; a lone season is just its name. */
@Composable
private fun SeasonSelector(library: LibraryApi, seriesId: String, series: SeriesState?, offline: Boolean) {
    val below = Modifier.fillMaxWidth().padding(horizontal = Layout.gutter)
    if (series == null || series.loadingSeasons) {
        if (!offline) Skeleton(Modifier.padding(horizontal = Layout.gutter).width(240.dp).height(Layout.minTarget))
        return
    }
    series.error?.let { error ->
        ErrorRow(error.message, stringResource(R.string.common_try_again), { library.openSeries(series.series) }, below)
        return
    }
    val seasons = series.seasons
    val selected = seasons.indexOfFirst { it.id == series.selectedSeasonId }
    when {
        seasons.isEmpty() -> Unit
        seasons.size == 1 -> SectionHeader(seasons[0].name, below)
        seasons.size <= 6 -> SegmentedRow(seasons.map { it.name }, selected,
            { library.selectSeason(seriesId, seasons[it].id) }, below.testTag("series-seasons"), tag = "series-season")
        else -> {
            val entries = seasons.mapIndexed { index, season -> DropdownItem(season.name, index.toString()) }
                .toPersistentList()
            Box(below.testTag("series-seasons")) {
                Dropdown(items = entries, onItemSelected = { library.selectSeason(seriesId, seasons[it.key.toInt()].id) },
                    modifier = Modifier.widthIn(max = 280.dp), selectedItem = entries.getOrNull(selected))
            }
        }
    }
}

private fun LazyListScope.episodeRows(app: AppContext, seriesId: String, series: SeriesState?, ready: Set<String>,
                                      busy: Boolean, offline: Boolean) {
    val found = series ?: return
    val page = found.episodes
    items(page.items, key = { "episode-${it.id}" }) { episode ->
        EpisodeRow(app.library, episode, upNext = episode.id == found.nextUp?.id,
            downloaded = episode.id in ready,
            enabled = !busy && (!offline || episode.id in ready),
            onPlay = { app.play(episode) }, onInfo = { app.navigation.push(Page.Detail(episode.id)) })
    }
    item("episodes-end") {
        val below = Modifier.fillMaxWidth().padding(horizontal = Layout.gutter)
        val error = page.error
        when {
            error != null -> ErrorRow(error.message, stringResource(R.string.common_try_again),
                { app.library.loadMoreEpisodes(seriesId) }, below)
            page.loading && page.items.isEmpty() -> Box(below, contentAlignment = Alignment.Center) { Spinner() }
            page.canLoadMore -> {
                LaunchedEffect(page.items.size) { app.library.loadMoreEpisodes(seriesId) }
                Box(below, contentAlignment = Alignment.Center) { Spinner() }
            }
            page.loaded && page.items.isEmpty() -> Text(stringResource(R.string.detail_no_episodes), below,
                style = UiSetTheme.typography.body, color = UiSetTheme.colorScheme.background.content.secondary)
        }
    }
}

/** A still, the number and name, two lines of what happens. Pressing plays; ⓘ opens the episode. */
@Composable
private fun EpisodeRow(library: LibraryApi, episode: LibraryItem, upNext: Boolean, downloaded: Boolean,
                       enabled: Boolean, onPlay: () -> Unit, onInfo: () -> Unit) {
    val secondary = UiSetTheme.colorScheme.background.content.secondary
    Row(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter - 8.dp).clip(RoundedCornerShape(16.dp))
        .clickable(enabled = enabled, onClick = onPlay).testTag("series-episode-${episode.id}").padding(8.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.Top) {
        EpisodeStill(library, episode, downloaded)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (episode.episodeNumber > 0) "${episode.episodeNumber} · ${episode.name}" else episode.name,
                    Modifier.weight(1f, fill = false), style = UiSetTheme.typography.bodySmallStrong, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                if (upNext) FormatBadge(stringResource(R.string.detail_up_next), emphasis = true)
            }
            runtimeText(episode.durationSeconds)?.let {
                Text(it, style = UiSetTheme.typography.caption, color = secondary)
            }
            if (episode.overview.isNotBlank()) Text(episode.overview, style = UiSetTheme.typography.bodySmall,
                color = secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        IconAction(Icons.Regular.Info, stringResource(R.string.detail_episode_details), onInfo,
            Modifier.testTag("series-episode-info-${episode.id}"))
    }
}

@Composable
private fun EpisodeStill(library: LibraryApi, episode: LibraryItem, downloaded: Boolean) {
    Box(Modifier.width(168.dp).height(94.dp).clip(RoundedCornerShape(12.dp))) {
        Artwork(library, episode, Modifier.fillMaxSize(), maxWidth = 400)
        Row(Modifier.align(Alignment.TopEnd).padding(4.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            if (downloaded) StillMark(Icons.Regular.Download, stringResource(R.string.common_downloaded))
            if (episode.played) StillMark(Icons.Regular.CheckAlt, stringResource(R.string.common_watched))
        }
        resumeFraction(episode)?.let { fraction ->
            val colors = UiSetTheme.colorScheme.progress
            Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(4.dp).background(colors.onMediaTrack)) {
                Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).height(4.dp)
                    .background(colors.onMediaIndicator))
            }
        }
    }
}

@Composable
private fun StillMark(icon: androidx.compose.ui.graphics.vector.ImageVector, description: String) {
    val role = UiSetTheme.colorScheme.onMedia
    Box(Modifier.clip(RoundedCornerShape(10.dp)).background(role.container.flat).padding(3.dp)) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(14.dp), tint = role.content.icon)
    }
}
