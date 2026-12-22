package com.illixion.convolution

import androidx.compose.ui.res.stringResource
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.text.input.PasswordVisualTransformation
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.input.SearchBar
import metavrx.uiset.compose.input.TextField as VrTextField
import metavrx.uiset.compose.theme.UiSetTheme
import androidx.compose.runtime.saveable.rememberSaveable
import com.illixion.convolution.data.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val Ink = Color(0xFF101016)
private val CardInk = Color(0xFF1D1D26)
private val Accent = Color(0xFFB9A2FF)

@Composable
fun ConvolutionTheme(content: @Composable () -> Unit) {
    val colors = darkColorScheme(
        primary = Accent, onPrimary = Ink, background = Ink, onBackground = Color(0xFFF5F3FA),
        surface = CardInk, onSurface = Color(0xFFF5F3FA), surfaceVariant = Color(0xFF292832),
        onSurfaceVariant = Color(0xFFC8C4D0)
    )
    MaterialTheme(colorScheme = colors) {
        UiSetTheme {
            Surface(color = colors.background, contentColor = colors.onBackground) { content() }
        }
    }
}

private enum class Destination(val label: Int) {
    Home(R.string.home), Movies(R.string.movies), Episodes(R.string.episodes), Search(R.string.search),
    Downloads(R.string.downloads)
}

/** [offline]: no server to ask, so only what is on the headset. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun LibraryBrowser(
    library: LibraryApi, state: LibraryState, downloads: List<DownloadEntry>, selected: LibraryItem?,
    status: String, busy: Boolean, offline: Boolean,
    onSelect: (LibraryItem) -> Unit, onBack: () -> Unit, onPlay: (LibraryItem, String) -> Unit,
    onOpenPlayer: () -> Unit,
) {
    var chosen by rememberSaveable { mutableStateOf(Destination.Home) }
    val tab = if (offline) Destination.Downloads else chosen
    var searchText by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(tab) {
        if (tab == Destination.Movies) library.openCatalog(Catalog.Movies)
        if (tab == Destination.Episodes) library.openCatalog(Catalog.Episodes)
    }

    Column(Modifier.fillMaxSize().background(Ink).padding(horizontal = 30.dp, vertical = 20.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (selected != null) {
                IconPill("‹", onBack)
                Spacer(Modifier.width(18.dp))
            }
            Column(Modifier.weight(1f)) {
                Text(selected?.name ?: stringResource(if (offline) R.string.downloads else R.string.library),
                    style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Spacer(Modifier.height(14.dp))

        if (selected != null) {
            Box(Modifier.weight(1f)) {
                DetailPage(library, selected, downloads.firstOrNull { it.item.id == selected.id }, busy, offline, onPlay)
            }
        } else {
            LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(22.dp), contentPadding = PaddingValues(bottom = 16.dp)) {
                when (tab) {
                    Destination.Home -> {
                        val featured = state.home.featured.firstOrNull()
                            ?: state.home.shelves.firstNotNullOfOrNull { it.items.firstOrNull() }
                        if (featured != null) item { FeaturedTitle(library, featured, onSelect) }
                        state.home.shelves.filter { it.items.isNotEmpty() }.forEach { shelf ->
                            item {
                                val title = when (shelf.id) {
                                    "continue" -> stringResource(R.string.continue_watching)
                                    "up-next" -> stringResource(R.string.up_next)
                                    "recent-movies" -> stringResource(R.string.recent_movies)
                                    "recent-shows" -> stringResource(R.string.recent_shows)
                                    else -> shelf.title
                                }
                                Shelf(library, title, shelf.items, onSelect)
                            }
                        }
                        progress(state.home.loading, state.home.error)
                    }
                    Destination.Movies, Destination.Episodes -> {
                        val kind = if (tab == Destination.Movies) Catalog.Movies else Catalog.Episodes
                        val list = state.catalog(kind)
                        item { Shelf(library, stringResource(tab.label), list.items, onSelect, large = true) }
                        progress(list.loading, list.error)
                        if (list.canLoadMore) item { LoadMore { library.loadMore(kind) } }
                    }
                    Destination.Search -> {
                        val results = state.search.results
                        item {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                SearchBar(query = searchText, onQueryChange = { searchText = it },
                                    placeholder = stringResource(R.string.search_jellyfin), modifier = Modifier.weight(1f),
                                    onSearch = { library.search(searchText) })
                                LabelButton(label = stringResource(R.string.search), enabled = searchText.isNotBlank(),
                                    onClick = { library.search(searchText) }, style = ButtonStyle.Secondary)
                            }
                        }
                        item { Shelf(library, stringResource(R.string.results), results.items, onSelect, large = true) }
                        if (results.loaded && results.items.isEmpty()) item {
                            Text(stringResource(R.string.matching_titles, 0), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        progress(results.loading, results.error)
                        if (results.canLoadMore) item { LoadMore { library.loadMoreSearch() } }
                    }
                    Destination.Downloads -> {
                        if (downloads.isEmpty()) item {
                            Text(stringResource(R.string.no_downloads), color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                        items(downloads, key = { it.scope + "/" + it.item.id }) { entry ->
                            DownloadRow(library, entry, onSelect, onPlay)
                        }
                    }
                }
                if (busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (status.isNotBlank()) item { Text(status, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }

        PlaybackDock(onOpen = onOpenPlayer)
        Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.Center) {
            Surface(shape = CircleShape, color = Color(0xFF26252E)) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    val destinations = if (offline) listOf(Destination.Downloads) else Destination.entries
                    destinations.forEach { destination ->
                        LabelButton(
                            label = stringResource(destination.label),
                            onClick = { chosen = destination; if (selected != null) onBack() },
                            style = if (tab == destination) ButtonStyle.Primary else ButtonStyle.Secondary,
                        )
                    }
                }
            }
        }
    }
}

private fun LazyListScope.progress(loading: Boolean, error: CoreError?) {
    if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
    if (error != null) item { Text(error.message, color = MaterialTheme.colorScheme.error) }
}

@Composable
private fun LoadMore(onClick: () -> Unit) {
    Button(onClick = onClick, modifier = Modifier.fillMaxWidth()) { Text(stringResource(R.string.load_more)) }
}

@Composable
private fun downloadStatus(entry: DownloadEntry): String = when (entry.status) {
    DownloadStatus.Queued -> stringResource(R.string.download_waiting)
    DownloadStatus.Running -> stringResource(R.string.downloading_percent,
        if (entry.totalBytes > 0) (entry.bytesDownloaded * 100 / entry.totalBytes).toInt() else 0)
    DownloadStatus.Ready -> stringResource(R.string.download_ready)
    DownloadStatus.Failed -> stringResource(R.string.download_failed)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DownloadRow(library: LibraryApi, entry: DownloadEntry, onSelect: (LibraryItem) -> Unit,
                        onPlay: (LibraryItem, String) -> Unit) {
    Surface(shape = RoundedCornerShape(18.dp), color = CardInk, modifier = Modifier.fillMaxWidth().clickable { onSelect(entry.item) }) {
        Row(Modifier.padding(12.dp), horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Poster(library, entry.item, Modifier.width(70.dp).height(100.dp))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(entry.item.name, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(downloadStatus(entry), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (entry.warnings.isNotEmpty()) Text(stringResource(R.string.download_may_not_play), style = MaterialTheme.typography.labelMedium, color = Accent)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (entry.status == DownloadStatus.Ready) LabelButton(label = stringResource(R.string.play), onClick = { onPlay(entry.item, "preferred") })
                    if (entry.status == DownloadStatus.Failed) LabelButton(label = stringResource(R.string.retry_download), onClick = { library.retryDownload(entry) })
                    LabelButton(
                        label = stringResource(if (entry.status == DownloadStatus.Queued || entry.status == DownloadStatus.Running)
                            R.string.cancel_download else R.string.remove_offline_download),
                        style = ButtonStyle.Secondary, onClick = { library.removeDownload(entry) })
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SignInPanel(
    server: String, onServer: (String) -> Unit, username: String, onUsername: (String) -> Unit,
    password: String, onPassword: (String) -> Unit, busy: Boolean, status: String,
    onSetup: () -> Unit, onSignIn: () -> Unit,
) {
    Box(Modifier.fillMaxSize().padding(20.dp).verticalScroll(rememberScrollState()), contentAlignment = Alignment.Center) {
        Surface(Modifier.widthIn(max = 480.dp).fillMaxWidth(), shape = RoundedCornerShape(24.dp), color = CardInk) {
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.sign_in_to_jellyfin), style = MaterialTheme.typography.titleLarge)
                VrTextField(value = server, onValueChange = onServer, label = stringResource(R.string.server_url), modifier = Modifier.fillMaxWidth())
                VrTextField(value = username, onValueChange = onUsername, label = stringResource(R.string.username), modifier = Modifier.fillMaxWidth())
                OutlinedTextField(password, onPassword, label = { Text(stringResource(R.string.password)) }, visualTransformation = PasswordVisualTransformation(), singleLine = true, modifier = Modifier.fillMaxWidth())
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    LabelButton(label = stringResource(R.string.sign_in), enabled = !busy, onClick = onSignIn)
                    LabelButton(label = stringResource(R.string.receive_settings), enabled = !busy, onClick = onSetup, style = ButtonStyle.Secondary)
                }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (status.isNotBlank()) Text(status, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun FeaturedTitle(library: LibraryApi, item: LibraryItem, onSelect: (LibraryItem) -> Unit) {
    Surface(shape = RoundedCornerShape(24.dp), color = CardInk, modifier = Modifier.fillMaxWidth().height(210.dp).clickable { onSelect(item) }) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Poster(library, item, Modifier.width(145.dp).fillMaxHeight())
            Column(Modifier.weight(1f).padding(horizontal = 26.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(item.name, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(metadata(item), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(item.overview.ifBlank { stringResource(R.string.open_details_to_see_playback_options) }, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            LabelButton(label = stringResource(R.string.view_details), onClick = { onSelect(item) }, modifier = Modifier.padding(end = 24.dp))
        }
    }
}

@Composable
private fun Shelf(library: LibraryApi, title: String, items: List<LibraryItem>, onSelect: (LibraryItem) -> Unit, large: Boolean = false) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Medium)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            items(items, key = { it.id }) { item ->
                Column(Modifier.width(if (large) 176.dp else 140.dp).clickable { onSelect(item) }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Poster(library, item, Modifier.fillMaxWidth().height(if (large) 224.dp else 184.dp))
                    Text(item.name, style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(metadata(item), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
            }
        }
    }
}

@Composable
private fun Poster(library: LibraryApi, item: LibraryItem, modifier: Modifier = Modifier) {
    val request = library.artwork(item, ArtworkKind.Poster, 600)
    val bitmap by produceState<Bitmap?>(null, request?.key) {
        value = request?.let { PosterCache[it.key] }
        if (value == null && request != null) {
            value = library.image(request)?.let { bytes ->
                withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
            }
            value?.let { PosterCache.put(request.key, it) }
        }
    }
    Surface(modifier.clip(RoundedCornerShape(14.dp)), color = Color(0xFF34323D)) {
        Box(contentAlignment = Alignment.Center) {
            val shown = bitmap
            if (shown != null) androidx.compose.foundation.Image(shown.asImageBitmap(), contentDescription = null, modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Text(item.name.take(1).uppercase(), style = MaterialTheme.typography.displayMedium, color = Accent)
        }
    }
}

/** Keyed by account and artwork version; emptied when the account goes. */
internal object PosterCache : LruCache<String, Bitmap>(24 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.byteCount
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DetailPage(library: LibraryApi, item: LibraryItem, download: DownloadEntry?, busy: Boolean, offline: Boolean,
                       onPlay: (LibraryItem, String) -> Unit) {
    LaunchedEffect(item.id, offline) { if (!offline) library.openDetail(item.id) }
    val resume = item.resumeSeconds?.takeIf { it > 30.0 }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            Poster(library, item, Modifier.width(210.dp).height(310.dp))
            Column(Modifier.weight(1f).padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(metadata(item), style = MaterialTheme.typography.titleMedium, color = Accent)
                Text(item.overview.ifBlank { stringResource(R.string.no_description_is_available_for_this_title) }, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (offline && download?.status != DownloadStatus.Ready) {
                    // Nothing to play until the server is back.
                } else Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LabelButton(label = stringResource(if (resume != null) R.string.resume else R.string.play),
                        enabled = !busy, onClick = { onPlay(item, "preferred") }, style = ButtonStyle.Primary)
                    if (!offline) OutlinedButton(enabled = !busy, onClick = { onPlay(item, "original") }) { Text(stringResource(R.string.original_quality)) }
                }
                if (!offline) {
                    TextButton(enabled = !busy, onClick = { onPlay(item, "choose") }) { Text(stringResource(R.string.more_playback_options)) }
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        OutlinedButton(onClick = { library.setFavorite(item, !item.favorite) }) { Text(stringResource(if (item.favorite) R.string.remove_favorite else R.string.favorite)) }
                        OutlinedButton(onClick = { library.setPlayed(item, !item.played) }) { Text(stringResource(if (item.played) R.string.mark_unwatched else R.string.mark_watched)) }
                    }
                }
                if (download != null) {
                    Text(downloadStatus(download), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (download.warnings.isNotEmpty()) Text(stringResource(R.string.download_may_not_play), color = Accent)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (download.status == DownloadStatus.Failed) OutlinedButton(onClick = { library.retryDownload(download) }) { Text(stringResource(R.string.retry_download)) }
                        OutlinedButton(onClick = { library.removeDownload(download) }) {
                            Text(stringResource(if (download.status == DownloadStatus.Queued || download.status == DownloadStatus.Running)
                                R.string.cancel_download else R.string.remove_offline_download))
                        }
                    }
                } else if (item.canDownload && !offline) {
                    OutlinedButton(enabled = !busy, onClick = { library.download(item) }) { Text(stringResource(R.string.download_for_offline)) }
                }
                if (resume != null) Text(stringResource(R.string.resume_at, clock(resume)), color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (item.stereo != "Mono") Text(stringResource(R.string.stereoscopic_format, item.stereo), color = Accent)
            }
        }
    }
}

@Composable
private fun PlaybackDock(onOpen: () -> Unit) {
    val playing by NowPlaying.state.collectAsState()
    val state = playing ?: return
    Surface(shape = RoundedCornerShape(18.dp), color = Color(0xFF22212A), modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp)) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(state.title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
            Text("${clock(state.positionSeconds)} / ${clock(state.durationSeconds)}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            IconPill(if (state.paused) "▶" else "Ⅱ") {
                if (state.paused) onOpen() else PlaybackSession.current()?.toggleVideo()
            }
            TextButton(onClick = onOpen) { Text(stringResource(R.string.player)) }
        }
    }
}

@Composable
fun SpatialSettingsPanel(titleCount: Int, onClose: () -> Unit, onSignOut: (() -> Unit)?, onSetup: () -> Unit, setupEnabled: Boolean) {
    Surface(Modifier.fillMaxSize(), color = Color(0xFF24232C), shape = RoundedCornerShape(24.dp)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.settings), Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium)
                LabelButton(label = stringResource(R.string.close), onClick = onClose, style = ButtonStyle.Secondary)
            }
            SettingsRow(stringResource(R.string.playback), stringResource(R.string.choose_stream_quality_and_subtitle_language_before_playbac))
            SettingsRow(stringResource(R.string.presentation), stringResource(R.string.play_beside_home_or_switch_to_the_movable_spatial_screen))
            if (titleCount > 0) SettingsRow(stringResource(R.string.library), stringResource(R.string.jellyfin_title_count, titleCount))
            LabelButton(label = stringResource(R.string.device_setup), onClick = onSetup, enabled = setupEnabled)
            AnalysisSettingsSection()
            if (onSignOut != null) {
                LabelButton(label = stringResource(R.string.sign_out_of_jellyfin), onClick = onSignOut, style = ButtonStyle.Secondary)
            }
        }
    }
}

@Composable
private fun SettingsRow(title: String, summary: String) {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Color(0xFF30303A)).padding(16.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        Text(summary, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun IconPill(label: String, onClick: () -> Unit) {
    Surface(shape = CircleShape, color = Color(0xFF34323D), modifier = Modifier.sizeIn(minWidth = 42.dp, minHeight = 42.dp).clickable(onClick = onClick)) {
        Box(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), contentAlignment = Alignment.Center) { Text(label, color = Color.White, style = MaterialTheme.typography.titleMedium) }
    }
}

private fun metadata(item: LibraryItem): String = listOfNotNull(
    item.year.takeIf { it > 0 }?.toString(),
    item.seriesName.takeIf { item.type == ItemType.Episode && it.isNotEmpty() },
    item.durationSeconds.takeIf { it > 0 }?.let { "${(it / 60).toInt()} min" },
).joinToString("  ·  ")

private fun clock(seconds: Double): String = "${seconds.toInt().coerceAtLeast(0) / 60}:${(seconds.toInt().coerceAtLeast(0) % 60).toString().padStart(2, '0')}"
