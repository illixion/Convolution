package com.illixion.convolution

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.input.SearchBar
import metavrx.uiset.compose.input.TextField as VrTextField
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URI

private data class StashEntry(val id: String, val title: String, val thumbnail: String, val image: String)
private data class StashPage(val entries: List<StashEntry>, val total: Int)
private const val PAGE_SIZE = 40

@Composable
internal fun StashPictures(albums: Boolean, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val prefs = remember(context) { context.getSharedPreferences("stash", android.content.Context.MODE_PRIVATE) }
    val setup = remember(context) { SetupStore(context) }
    val legacySecrets = remember(context) { SecureStore(context, "stash-secrets") }
    var connection by remember {
        mutableStateOf(setup.stash() ?: prefs.getString("server", null)?.let {
            StashConnection(it, legacySecrets.get("apiKey").orEmpty())
        })
    }
    var editing by remember { mutableStateOf(connection == null) }
    var server by remember { mutableStateOf(connection?.server.orEmpty()) }
    var apiKey by remember { mutableStateOf(connection?.key.orEmpty()) }
    var setupError by remember { mutableStateOf("") }

    Column(modifier.padding(horizontal = 30.dp, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(if (albums) "Albums" else "Pictures", Modifier.weight(1f), style = MaterialTheme.typography.headlineSmall)
            if (!editing) LabelButton(label = "Stash settings", onClick = { editing = true }, style = ButtonStyle.Secondary)
        }

        if (editing) {
            VrTextField(value = server, label = "Stash server URL", onValueChange = { server = it })
            OutlinedTextField(apiKey, { apiKey = it }, label = { Text("API key (optional)") }, singleLine = true,
                visualTransformation = PasswordVisualTransformation())
            if (setupError.isNotEmpty()) Text(setupError, color = MaterialTheme.colorScheme.error)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LabelButton(label = "Connect", onClick = {
                    val address = server.trim()
                    val uri = runCatching { URI(address) }.getOrNull()
                    if (uri == null || uri.scheme !in listOf("http", "https") || uri.host == null ||
                        uri.userInfo != null || uri.query != null || uri.fragment != null) {
                        setupError = "Enter a Stash server URL."
                    } else {
                        try {
                            val key = apiKey.trim()
                            val updated = StashConnection(address, key)
                            setup.saveStash(updated)
                            connection = updated
                            setupError = ""
                            editing = false
                        } catch (_: Exception) {
                            setupError = "Could not save the Stash connection."
                        }
                    }
                })
                connection?.let { saved ->
                    LabelButton(label = "Cancel", style = ButtonStyle.Secondary, onClick = {
                        server = saved.server
                        apiKey = saved.key
                        setupError = ""
                        editing = false
                    })
                }
            }
        } else {
            connection?.let { saved ->
                key(saved, albums) { StashBrowser(saved, albums, Modifier.weight(1f)) }
            }
        }
    }
}

@Composable
private fun StashBrowser(connection: StashConnection, albums: Boolean, modifier: Modifier) {
    var album by remember { mutableStateOf<StashEntry?>(null) }
    val showAlbums = albums && album == null
    Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        album?.let { current ->
            BackHandler { album = null }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                LabelButton(label = "Back to albums", onClick = { album = null }, style = ButtonStyle.Secondary)
                Text(current.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        key(album?.id, showAlbums) {
            StashGrid(connection, showAlbums, album?.id, Modifier.weight(1f), onOpenAlbum = { album = it })
        }
    }
}

@Composable
private fun StashGrid(
    connection: StashConnection, albums: Boolean, albumId: String?, modifier: Modifier,
    onOpenAlbum: (StashEntry) -> Unit,
) {
    var input by rememberSaveable { mutableStateOf("") }
    var query by remember { mutableStateOf("") }
    var page by remember { mutableIntStateOf(1) }
    var retry by remember { mutableIntStateOf(0) }
    var entries by remember { mutableStateOf(emptyList<StashEntry>()) }
    var total by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var selectedIndex by remember { mutableIntStateOf(-1) }
    val gridState = rememberLazyGridState()

    LaunchedEffect(query, page, retry) {
        loading = true
        failed = false
        try {
            val result = withContext(Dispatchers.IO) { requestPage(connection, albums, albumId, query, page) }
            entries = if (page == 1) result.entries else (entries + result.entries).distinctBy { it.id }
            total = result.total
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            failed = true
        } finally {
            loading = false
        }
    }

    val opened = entries.getOrNull(selectedIndex)
    if (opened != null) {
        BackHandler { selectedIndex = -1 }
        Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                LabelButton(label = "Back", onClick = { selectedIndex = -1 }, style = ButtonStyle.Secondary)
                Text(opened.title.ifBlank { "Picture" }, modifier = Modifier.weight(1f), maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                LabelButton(label = "Previous", enabled = selectedIndex > 0,
                    onClick = { selectedIndex-- }, style = ButtonStyle.Secondary)
                LabelButton(label = "Next", enabled = selectedIndex < entries.lastIndex,
                    onClick = { selectedIndex++ }, style = ButtonStyle.Secondary)
            }
            key(opened.id) {
                StashImage(connection, opened.image, opened.title, Modifier.fillMaxWidth().weight(1f), fullSize = true)
            }
        }
        return
    }

    val search: (String) -> Unit = { text ->
        val next = text.trim()
        if (next != query) {
            entries = emptyList()
            total = 0
            page = 1
            query = next
        }
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            SearchBar(query = input, onQueryChange = { input = it }, onSearch = { search(input) },
                onClear = { search("") }, placeholder = if (albums) "Search albums" else "Search pictures",
                modifier = Modifier.weight(1f))
            LabelButton(label = "Search", onClick = { search(input) }, style = ButtonStyle.Secondary)
        }
        LazyVerticalGrid(columns = GridCells.Adaptive(150.dp), state = gridState, modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(entries, key = { it.id }) { entry ->
                Column(Modifier.clickable {
                    if (albums) onOpenAlbum(entry) else selectedIndex = entries.indexOf(entry)
                }, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    StashImage(connection, entry.thumbnail, entry.title, Modifier.fillMaxWidth().aspectRatio(1f))
                    if (entry.title.isNotBlank()) Text(entry.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        when {
            loading -> LinearProgressIndicator(Modifier.fillMaxWidth())
            failed -> Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Could not load Stash. Check the server address and API key.")
                LabelButton(label = "Retry", onClick = { retry++ })
            }
            entries.isEmpty() -> Text(if (albums) "No albums found." else "No pictures found.")
            page.toLong() * PAGE_SIZE < total -> LabelButton(label = "Load more", onClick = { page++ }, style = ButtonStyle.Secondary)
        }
    }
}

private fun requestPage(connection: StashConnection, albums: Boolean, albumId: String?, query: String, page: Int): StashPage {
    val command = JSONObject().put("operation", if (albums) "stashAlbums" else "stashPictures")
        .put("server", connection.server).put("stashKey", connection.key)
        .put("parentID", albumId).put("text", query).put("page", page).put("limit", PAGE_SIZE)
    val result = CoreBridge.call(command)
    val items = result.getJSONArray("items")
    return StashPage((0 until items.length()).map { index ->
        val item = items.getJSONObject(index)
        StashEntry(item.getString("id"), item.getString("title"), item.getString("thumbnail"), item.optString("image"))
    }, result.getInt("count"))
}

@Composable
private fun StashImage(connection: StashConnection, path: String, title: String, modifier: Modifier, fullSize: Boolean = false) {
    var image by remember(connection, path) { mutableStateOf<Bitmap?>(null) }
    var loading by remember(connection, path) { mutableStateOf(true) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    LaunchedEffect(connection, path, fullSize) {
        try {
            image = withContext(Dispatchers.IO) { readImage(connection, path, if (fullSize) 2048 else 384) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            image = null
        } finally {
            loading = false
        }
    }
    var frame = modifier.background(MaterialTheme.colorScheme.surfaceVariant)
    if (fullSize) frame = frame.pointerInput(path) {
        detectTransformGestures { _, pan, zoom, _ ->
            scale = (scale * zoom).coerceIn(1f, 4f)
            val maxX = size.width * (scale - 1f) / 2
            val maxY = size.height * (scale - 1f) / 2
            offset = Offset((offset.x + pan.x).coerceIn(-maxX, maxX), (offset.y + pan.y).coerceIn(-maxY, maxY))
        }
    }
    Box(frame, contentAlignment = Alignment.Center) {
        val bitmap = image
        when {
            bitmap != null -> Image(bitmap.asImageBitmap(), contentDescription = title.ifBlank { "Stash picture" },
                modifier = Modifier.fillMaxSize().graphicsLayer {
                    clip = true
                    scaleX = scale
                    scaleY = scale
                    translationX = offset.x
                    translationY = offset.y
                }, contentScale = if (fullSize) ContentScale.Fit else ContentScale.Crop)
            fullSize && loading -> CircularProgressIndicator()
            fullSize -> Text("Could not load picture.")
        }
    }
}

private fun readImage(connection: StashConnection, path: String, maxSide: Int): Bitmap? {
    if (path.isBlank()) return null
    val base = URI(connection.server.trimEnd('/') + "/")
    val uri = base.resolve(path)
    fun port(url: URI) = if (url.port != -1) url.port else if (url.scheme == "https") 443 else 80
    if (!uri.scheme.equals(base.scheme, ignoreCase = true) ||
        !uri.host.equals(base.host, ignoreCase = true) || port(uri) != port(base) || uri.userInfo != null) return null

    fun <T> read(decode: (java.io.InputStream) -> T): T? {
        val request = uri.toURL().openConnection() as HttpURLConnection
        request.connectTimeout = 8000
        request.readTimeout = 8000
        request.instanceFollowRedirects = false
        if (connection.key.isNotEmpty()) {
            val header = if (connection.key.startsWith("Bearer ", ignoreCase = true)) "Authorization" else "ApiKey"
            request.setRequestProperty(header, connection.key)
        }
        return try {
            if (request.responseCode == HttpURLConnection.HTTP_OK) request.inputStream.use(decode) else null
        } finally {
            request.disconnect()
        }
    }

    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    read { BitmapFactory.decodeStream(it, null, bounds) }
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
    var sample = 1
    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > maxSide) sample *= 2
    val options = BitmapFactory.Options().apply { inSampleSize = sample }
    return read { BitmapFactory.decodeStream(it, null, options) }
}
