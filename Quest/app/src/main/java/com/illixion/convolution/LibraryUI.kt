package com.illixion.convolution

import androidx.compose.ui.res.stringResource
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.HttpURLConnection
import java.net.URL
import org.json.JSONObject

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

@Composable
fun LibraryBrowser(
    items: List<JSONObject>, shelves: List<JSONObject>, searchItems: List<JSONObject>, selected: JSONObject?, status: String, busy: Boolean,
    onSelect: (JSONObject) -> Unit, onBack: () -> Unit, onPlay: (JSONObject, String) -> Unit,
    onLoadMore: (Boolean) -> Unit, onSearch: (String) -> Unit,
    onStateChange: (JSONObject, Boolean?, Boolean?) -> Unit,
    onDownload: (JSONObject) -> Unit,
    onOpenPlayer: () -> Unit,
) {
    var tab by remember { mutableStateOf("Home") }
    var searchText by remember { mutableStateOf("") }
    val movies = remember(items) { items.filter { it.optString("type") != "Episode" } }
    val episodes = remember(items) { items.filter { it.optString("type") == "Episode" } }
    val resume = remember(items) { items.filter { it.optDouble("position") > 30.0 } }
    val newest = remember(items) { items.sortedByDescending { it.optString("dateCreated") } }
    val active = when (tab) { "Movies" -> movies; "Episodes" -> episodes; "Search" -> searchItems; else -> items }

    Column(Modifier.fillMaxSize().background(Ink).padding(horizontal = 30.dp, vertical = 20.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (selected != null) {
                IconPill("‹", onBack)
                Spacer(Modifier.width(18.dp))
            }
            Column(Modifier.weight(1f)) {
                Text(if (selected == null) stringResource(R.string.library) else selected.optString("name"), style = MaterialTheme.typography.headlineSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Spacer(Modifier.height(14.dp))

        if (selected != null) {
            Box(Modifier.weight(1f)) {
                DetailPage(selected, busy, onPlay, onStateChange, onDownload)
            }
        } else {
            LazyColumn(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(22.dp), contentPadding = PaddingValues(bottom = 16.dp)) {
                if (tab == "Home" && shelves.isNotEmpty()) {
                    val featured = shelves.firstNotNullOfOrNull { it.optJSONArray("items")?.objects()?.firstOrNull() }
                    if (featured != null) item { FeaturedTitle(featured, onSelect) }
                    shelves.forEach { shelf ->
                        val shelfItems=shelf.optJSONArray("items")?.objects().orEmpty()
                        if (shelfItems.isNotEmpty()) item {
                            val title = when (shelf.optString("id")) {
                                "continue" -> stringResource(R.string.continue_watching)
                                "up-next" -> stringResource(R.string.up_next)
                                "recent-movies" -> stringResource(R.string.recent_movies)
                                "recent-shows" -> stringResource(R.string.recent_shows)
                                else -> shelf.optString("title")
                            }
                            Shelf(title, shelfItems, onSelect)
                        }
                    }
                } else if (tab == "Home" && items.isNotEmpty()) {
                    item { FeaturedTitle(newest.first(), onSelect) }
                    if (resume.isNotEmpty()) item { Shelf(stringResource(R.string.continue_watching), resume, onSelect) }
                    if (newest.isNotEmpty()) item { Shelf(stringResource(R.string.recently_added), newest.take(20), onSelect) }
                    if (movies.isNotEmpty()) item { Shelf(stringResource(R.string.movies), movies.take(20), onSelect) }
                    if (episodes.isNotEmpty()) item { Shelf(stringResource(R.string.episodes), episodes.take(20), onSelect) }
                } else {
                    if(tab == "Search") item {
                        Row(verticalAlignment=Alignment.CenterVertically,horizontalArrangement=Arrangement.spacedBy(10.dp)) {
                            SearchBar(query = searchText, onQueryChange = { searchText = it },
                                placeholder = stringResource(R.string.search_jellyfin), modifier = Modifier.weight(1f),
                                onSearch = { if (!busy && searchText.isNotBlank()) onSearch(searchText) })
                            LabelButton(label = "Search", enabled = !busy && searchText.isNotBlank(),
                                onClick = { onSearch(searchText) }, style = ButtonStyle.Secondary)
                        }
                    }
                    item { Shelf(if (tab == "Episodes") stringResource(R.string.episodes) else if(tab=="Search") stringResource(R.string.results) else stringResource(R.string.movies), active, onSelect, large = true) }
                    val canLoadMore=if(tab=="Search") LibrarySession.nextSearchIndex>=0 else LibrarySession.nextCatalogIndex>=0
                    if(canLoadMore) item {
                        Button(enabled=!busy,onClick={onLoadMore(tab=="Search")},modifier=Modifier.fillMaxWidth()) {Text(if(busy) stringResource(R.string.loading) else stringResource(R.string.load_more))}
                    }
                }
                if (items.isEmpty()) item { Text(stringResource(R.string.your_jellyfin_library_will_appear_here_after_sign_in), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                if (busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (status.isNotBlank()) item { Text(status, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }

        PlaybackDock(onOpen = onOpenPlayer)
        Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.Center) {
            Surface(shape = CircleShape, color = Color(0xFF26252E)) {
                Row(Modifier.padding(horizontal = 14.dp, vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    listOf("Home" to R.string.home, "Movies" to R.string.movies,
                        "Episodes" to R.string.episodes, "Search" to R.string.search).forEach { (destination, label) ->
                        LabelButton(
                            label = stringResource(label),
                            onClick = { tab = destination; if (selected != null) onBack() },
                            style = if (tab == destination) ButtonStyle.Primary else ButtonStyle.Secondary,
                        )
                    }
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
private fun FeaturedTitle(item: JSONObject, onSelect: (JSONObject) -> Unit) {
    Surface(shape = RoundedCornerShape(24.dp), color = CardInk, modifier = Modifier.fillMaxWidth().height(210.dp).clickable { onSelect(item) }) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Poster(item, Modifier.width(145.dp).fillMaxHeight())
            Column(Modifier.weight(1f).padding(horizontal = 26.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(item.optString("name"), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(metadata(item), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Text(item.optString("overview").ifBlank { stringResource(R.string.open_details_to_see_playback_options) }, style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            LabelButton(label = stringResource(R.string.view_details), onClick = { onSelect(item) }, modifier = Modifier.padding(end = 24.dp))
        }
    }
}

@Composable
private fun Shelf(title: String, items: List<JSONObject>, onSelect: (JSONObject) -> Unit, large: Boolean = false) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Medium)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            items(items, key = { it.optString("id") }) { item ->
                Column(Modifier.width(if (large) 176.dp else 140.dp).clickable { onSelect(item) }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Poster(item, Modifier.fillMaxWidth().height(if (large) 224.dp else 184.dp))
                    Text(item.optString("name"), style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(metadata(item), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
            }
        }
    }
}

@Composable
private fun Poster(item: JSONObject, modifier: Modifier = Modifier) {
    val id = item.optString("id")
    val bitmap by produceState<Bitmap?>(null, id, LibrarySession.server, LibrarySession.authorization) {
        value = PosterCache[id]
        if (value == null && item.optBoolean("hasPoster")) {
            value = withContext(Dispatchers.IO) { loadPoster(id) }
            value?.let { PosterCache.put(id, it) }
        }
    }
    Surface(modifier.clip(RoundedCornerShape(14.dp)), color = Color(0xFF34323D)) {
        Box(contentAlignment = Alignment.Center) {
            if (bitmap != null) androidx.compose.foundation.Image(bitmap!!.asImageBitmap(), contentDescription = null, modifier = Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Text(item.optString("name").take(1).uppercase(), style = MaterialTheme.typography.displayMedium, color = Accent)
        }
    }
}

private object PosterCache : LruCache<String, Bitmap>(24 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.byteCount
}

private fun loadPoster(id: String): Bitmap? = try {
    val url = URL("${LibrarySession.server.trimEnd('/')}/Items/$id/Images/Primary?maxWidth=600")
    (url.openConnection() as HttpURLConnection).run {
        connectTimeout = 8000; readTimeout = 8000
        setRequestProperty("Authorization", LibrarySession.authorization)
        try { if (responseCode == 200) inputStream.use { BitmapFactory.decodeStream(it) } else null }
        finally { disconnect() }
    }
} catch (_: Exception) { null }

@Composable
private fun DetailPage(item: JSONObject, busy: Boolean, onPlay: (JSONObject, String) -> Unit,
                       onStateChange: (JSONObject, Boolean?, Boolean?) -> Unit,
                       onDownload: (JSONObject) -> Unit) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            Poster(item, Modifier.width(210.dp).height(310.dp))
            Column(Modifier.weight(1f).padding(top = 10.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(metadata(item), style = MaterialTheme.typography.titleMedium, color = Accent)
                Text(item.optString("overview").ifBlank { stringResource(R.string.no_description_is_available_for_this_title) }, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LabelButton(label = if (item.optDouble("position") > 30.0) stringResource(R.string.resume) else stringResource(R.string.play),
                        enabled = !busy, onClick = { onPlay(item, "preferred") }, style = ButtonStyle.Primary)
                    OutlinedButton(enabled = !busy, onClick = { onPlay(item, "original") }) { Text(stringResource(R.string.original_quality)) }
                }
                TextButton(enabled = !busy, onClick = { onPlay(item, "choose") }) { Text(stringResource(R.string.more_playback_options)) }
                Row(horizontalArrangement=Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(enabled=!busy,onClick={onStateChange(item,!item.optBoolean("favorite"),null)}) {Text(if(item.optBoolean("favorite")) stringResource(R.string.remove_favorite) else stringResource(R.string.favorite))}
                    OutlinedButton(enabled=!busy,onClick={onStateChange(item,null,!item.optBoolean("played"))}) {Text(if(item.optBoolean("played")) stringResource(R.string.mark_unwatched) else stringResource(R.string.mark_watched))}
                }
                if(item.optBoolean("canDownload")) OutlinedButton(enabled=!busy,onClick={onDownload(item)}) {Text(if(item.optBoolean("downloaded")) stringResource(R.string.remove_offline_download) else stringResource(R.string.download_for_offline))}
                if (item.optDouble("position") > 30.0) Text(stringResource(R.string.resume_at, clock(item.optDouble("position"))), color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (item.optString("stereo") != "Mono") Text(stringResource(R.string.stereoscopic_format, item.optString("stereo")), color = Accent)
            }
        }
    }
}

@Composable
private fun PlaybackDock(onOpen: () -> Unit) {
    val session = PlaybackSession.current() ?: return
    var paused by remember { mutableStateOf(session.paused()) }
    var position by remember { mutableIntStateOf(session.position().toInt()) }
    var duration by remember { mutableIntStateOf(session.duration().toInt()) }
    LaunchedEffect(session) { while (true) { paused = session.paused(); position = session.position().toInt(); duration = session.duration().toInt(); kotlinx.coroutines.delay(500) } }
    Surface(shape = RoundedCornerShape(18.dp), color = Color(0xFF22212A), modifier = Modifier.fillMaxWidth().heightIn(min = 64.dp)) {
        Row(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Text(session.title(), Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium)
            Text("${clock(position.toDouble())} / ${clock(duration.toDouble())}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            IconPill(if (paused) "▶" else "Ⅱ") {
                if (paused) onOpen() else { session.toggleVideo(); paused = true }
            }
            TextButton(onClick = onOpen) { Text(stringResource(R.string.player)) }
        }
    }
}

@Composable
fun SpatialSettingsPanel(onClose: () -> Unit, onSignOut: (() -> Unit)?, onSetup: () -> Unit, setupEnabled: Boolean) {
    Surface(Modifier.fillMaxSize(), color = Color(0xFF24232C), shape = RoundedCornerShape(24.dp)) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.settings), Modifier.weight(1f), style = MaterialTheme.typography.headlineMedium)
                LabelButton(label = stringResource(R.string.close), onClick = onClose, style = ButtonStyle.Secondary)
            }
            SettingsRow(stringResource(R.string.playback), stringResource(R.string.choose_stream_quality_and_subtitle_language_before_playbac))
            SettingsRow(stringResource(R.string.presentation), stringResource(R.string.play_beside_home_or_switch_to_the_movable_spatial_screen))
            SettingsRow(stringResource(R.string.library), stringResource(R.string.jellyfin_title_count, LibrarySession.catalog.size))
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

private fun metadata(item: JSONObject): String = listOfNotNull(
    item.optInt("year").takeIf { it > 0 }?.toString(),
    item.optString("type").takeIf { it == "Episode" }?.let { item.optString("series") },
    item.optDouble("duration").takeIf { it > 0 }?.let { "${(it / 60).toInt()} min" },
).joinToString("  ·  ")

private fun clock(seconds: Double): String = "${seconds.toInt().coerceAtLeast(0) / 60}:${(seconds.toInt().coerceAtLeast(0) % 60).toString().padStart(2, '0')}"
private fun org.json.JSONArray.objects(): List<JSONObject> = (0 until length()).mapNotNull { optJSONObject(it) }
