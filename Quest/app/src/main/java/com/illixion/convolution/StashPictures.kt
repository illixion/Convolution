package com.illixion.convolution

import androidx.compose.ui.res.stringResource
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
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.currentStateAsState
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.input.SearchBar
import metavrx.uiset.compose.input.TextField as VrTextField
import metavrx.uiset.compose.slider.Slider as VrSlider
import metavrx.uiset.compose.slider.SliderSize
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URI

private data class StashEntry(val id: String, val title: String, val thumbnail: String, val image: String)
private data class StashPage(val entries: List<StashEntry>, val total: Int)
private const val PAGE_SIZE = 40

@Composable
internal fun StashPictures(albums: Boolean, onSetup: () -> Unit, modifier: Modifier = Modifier) {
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
            Text(if (albums) stringResource(R.string.albums) else stringResource(R.string.pictures), Modifier.weight(1f), style = MaterialTheme.typography.headlineSmall)
            if (!editing) LabelButton(label = stringResource(R.string.stash_settings), onClick = { editing = true }, style = ButtonStyle.Secondary)
        }

        if (editing) {
            VrTextField(value = server, label = stringResource(R.string.stash_server_url), onValueChange = { server = it },
                modifier = Modifier.testTag("stash-server"))
            OutlinedTextField(apiKey, { apiKey = it }, label = { Text(stringResource(R.string.api_key_optional)) }, singleLine = true,
                modifier = Modifier.fillMaxWidth(),
                visualTransformation = PasswordVisualTransformation())
            if (setupError.isNotEmpty()) Text(setupError, color = MaterialTheme.colorScheme.error)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LabelButton(label = stringResource(R.string.connect), onClick = {
                    val address = server.trim()
                    val uri = runCatching { URI(address) }.getOrNull()
                    if (uri == null || uri.scheme !in listOf("http", "https") || uri.host == null ||
                        uri.userInfo != null || uri.query != null || uri.fragment != null) {
                        setupError = context.getString(R.string.enter_a_stash_server_url)
                    } else {
                        try {
                            val key = apiKey.trim()
                            val updated = StashConnection(address, key)
                            setup.saveStash(updated)
                            connection = updated
                            setupError = ""
                            editing = false
                        } catch (_: Exception) {
                            setupError = context.getString(R.string.could_not_save_the_stash_connection)
                        }
                    }
                })
                LabelButton(label = stringResource(R.string.receive_settings), onClick = onSetup, style = ButtonStyle.Secondary)
                connection?.let { saved ->
                    LabelButton(label = stringResource(R.string.cancel), style = ButtonStyle.Secondary, onClick = {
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
                LabelButton(label = stringResource(R.string.back_to_albums), onClick = { album = null }, style = ButtonStyle.Secondary)
                Text(current.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        key(album?.id, showAlbums) {
            StashGrid(connection, showAlbums, album?.id, Modifier.weight(1f), onOpenAlbum = { album = it })
        }
    }
}

@Composable
@OptIn(ExperimentalLayoutApi::class)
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
    var playing by remember { mutableStateOf(false) }
    var waitingForNextPage by remember { mutableStateOf(false) }
    var displaySeconds by rememberSaveable { mutableIntStateOf(5) }
    var stereo by remember { mutableStateOf(false) }
    var confirmModelDownload by remember { mutableStateOf(false) }
    var imageSettled by remember(selectedIndex, stereo) { mutableStateOf(false) }
    val context = LocalContext.current
    val supportsStereo = remember { WindowStereo.supported() }
    val gridState = rememberLazyGridState()
    val lifecycleState by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val hasMore = page.toLong() * PAGE_SIZE < total
    if (playing) {
        val view = LocalView.current
        DisposableEffect(view) {
            val keepScreenOn = view.keepScreenOn
            view.keepScreenOn = true
            onDispose { view.keepScreenOn = keepScreenOn }
        }
    }

    LaunchedEffect(query, page, retry) {
        loading = true
        failed = false
        try {
            val result = withContext(Dispatchers.IO) { requestPage(connection, albums, albumId, query, page) }
            val newIndex = entries.size
            entries = if (page == 1) result.entries else (entries + result.entries).distinctBy { it.id }
            total = result.total
            if (waitingForNextPage) {
                waitingForNextPage = false
                if (selectedIndex == newIndex - 1 && newIndex < entries.size) selectedIndex = newIndex
                else playing = false
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            failed = true
            playing = false
        } finally {
            loading = false
        }
    }

    fun goBack() {
        playing = false
        waitingForNextPage = false
        stereo = false
        selectedIndex = -1
    }

    fun advance() {
        when {
            selectedIndex < entries.lastIndex -> selectedIndex++
            loading -> waitingForNextPage = true
            failed || hasMore -> {
                waitingForNextPage = true
                if (failed) retry++ else page++
            }
            else -> playing = false
        }
    }

    LaunchedEffect(playing, selectedIndex, imageSettled, displaySeconds, lifecycleState, waitingForNextPage, confirmModelDownload) {
        if (playing && imageSettled && !waitingForNextPage && !confirmModelDownload &&
            lifecycleState.isAtLeast(Lifecycle.State.RESUMED)) {
            delay(displaySeconds * 1000L)
            advance()
        }
    }

    val opened = entries.getOrNull(selectedIndex)
    if (opened != null) {
        BackHandler { goBack() }
        var brightness by rememberSaveable { mutableFloatStateOf(0f) }
        var contrast by rememberSaveable { mutableFloatStateOf(1f) }
        var saturation by rememberSaveable { mutableFloatStateOf(1f) }
        var adjusting by remember { mutableStateOf(false) }
        var choosingInterval by remember { mutableStateOf(false) }
        Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                LabelButton(label = stringResource(R.string.back_to_grid), onClick = ::goBack, style = ButtonStyle.Secondary)
                Text(opened.title.ifBlank { stringResource(R.string.picture) }, modifier = Modifier.weight(1f), maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                Text(stringResource(R.string.photo_position, selectedIndex + 1, total), modifier = Modifier.testTag("stash-photo-position"),
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            BoxWithConstraints(Modifier.fillMaxWidth().weight(1f)) {
                val sidePanel = maxWidth >= 680.dp
                val controls: @Composable (Modifier) -> Unit = { panelModifier ->
                    Surface(panelModifier, color = MaterialTheme.colorScheme.surface, shape = MaterialTheme.shapes.large) {
                        Column(Modifier.padding(12.dp)) {
                            PhotoAdjustment(stringResource(R.string.brightness), brightness, -0.5f..0.5f) { brightness = it }
                            PhotoAdjustment(stringResource(R.string.contrast), contrast, 0.5f..1.5f) { contrast = it }
                            PhotoAdjustment(stringResource(R.string.saturation), saturation, 0f..2f) { saturation = it }
                            LabelButton(label = stringResource(R.string.reset_adjustments), style = ButtonStyle.Secondary, onClick = {
                                brightness = 0f
                                contrast = 1f
                                saturation = 1f
                            })
                        }
                    }
                }
                Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(Modifier.fillMaxWidth().weight(1f), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        key(opened.id) {
                            StashImage(connection, opened.image, opened.title, Modifier.weight(1f).fillMaxHeight(),
                                fullSize = true, adjustment = photoColorFilter(brightness, contrast, saturation),
                                stereo = stereo,
                                onSettled = { imageSettled = true })
                        }
                        if (adjusting && sidePanel) controls(Modifier.width(300.dp))
                    }
                    if (adjusting && !sidePanel) controls(Modifier.fillMaxWidth())
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                LabelButton(label = stringResource(R.string.previous), enabled = selectedIndex > 0,
                    onClick = { waitingForNextPage = false; selectedIndex-- }, style = ButtonStyle.Secondary)
                LabelButton(label = if (failed && selectedIndex == entries.lastIndex) stringResource(R.string.retry_next_page) else stringResource(R.string.next),
                    enabled = !waitingForNextPage && (selectedIndex < entries.lastIndex || hasMore || failed),
                    onClick = ::advance, style = ButtonStyle.Secondary)
                LabelButton(label = if (playing) stringResource(R.string.pause_slideshow) else stringResource(R.string.play_slideshow),
                    modifier = Modifier.testTag("stash-slideshow-toggle"), onClick = {
                        if (playing) {
                            playing = false
                            waitingForNextPage = false
                        }
                        else {
                            if (selectedIndex == entries.lastIndex && !hasMore && !failed) selectedIndex = 0
                            playing = true
                        }
                    })
                Box {
                    LabelButton(label = stringResource(R.string.slideshow_interval, displaySeconds), style = ButtonStyle.Secondary,
                        onClick = { choosingInterval = true })
                    DropdownMenu(expanded = choosingInterval, onDismissRequest = { choosingInterval = false }) {
                        listOf(3, 5, 10, 20).forEach { seconds ->
                            DropdownMenuItem(text = { Text(stringResource(R.string.seconds_short, seconds)) }, onClick = {
                                displaySeconds = seconds
                                choosingInterval = false
                            })
                        }
                    }
                }
                if (supportsStereo) LabelButton(label = if (stereo) stringResource(R.string.show_2d) else stringResource(R.string.ai_3d),
                    modifier = Modifier.testTag("stash-photo-ai3d"),
                    style = ButtonStyle.Secondary, onClick = {
                        if (stereo) stereo = false
                        else if (PhotoDepth.installed(context)) { adjusting = false; stereo = true }
                        else confirmModelDownload = true
                    })
                if (!stereo) LabelButton(label = if (adjusting) stringResource(R.string.hide_adjustments) else stringResource(R.string.adjustments),
                    style = ButtonStyle.Secondary, onClick = { adjusting = !adjusting })
            }
            if (waitingForNextPage) LinearProgressIndicator(Modifier.fillMaxWidth())
        }
        if (confirmModelDownload) AlertDialog(
            onDismissRequest = { confirmModelDownload = false },
            title = { Text(stringResource(R.string.download_ai_3d_model)) },
            text = { Text(stringResource(R.string.download_the_100_mb_depth_anything_v2_small_model_photo_de)) },
            confirmButton = {
                LabelButton(label = stringResource(R.string.download), onClick = {
                    confirmModelDownload = false
                    adjusting = false
                    stereo = true
                })
            },
            dismissButton = { TextButton(onClick = { confirmModelDownload = false }) { Text(stringResource(R.string.cancel)) } },
        )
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
                onClear = { search("") }, placeholder = if (albums) stringResource(R.string.search_albums) else stringResource(R.string.search_pictures),
                modifier = Modifier.weight(1f))
            LabelButton(label = stringResource(R.string.search), onClick = { search(input) }, style = ButtonStyle.Secondary)
            if (!albums && entries.isNotEmpty()) {
                LabelButton(label = stringResource(R.string.play_slideshow), onClick = { selectedIndex = 0; playing = true })
            }
        }
        LazyVerticalGrid(columns = GridCells.Adaptive(150.dp), state = gridState, modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(entries, key = { it.id }) { entry ->
                val label = if (albums) stringResource(R.string.open_album) else stringResource(R.string.open_picture)
                Column(Modifier.testTag("stash-item-${entry.id}").clickable(onClickLabel = label) {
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
                Text(stringResource(R.string.could_not_load_stash_check_the_server_address_and_api_key))
                LabelButton(label = stringResource(R.string.retry), onClick = { retry++ })
            }
            entries.isEmpty() -> Text(if (albums) stringResource(R.string.no_albums_found) else stringResource(R.string.no_pictures_found))
            page.toLong() * PAGE_SIZE < total -> LabelButton(label = stringResource(R.string.load_more), onClick = { page++ }, style = ButtonStyle.Secondary)
        }
    }
}

@Composable
private fun PhotoAdjustment(label: String, value: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.width(110.dp))
        VrSlider(modifier = Modifier.weight(1f), contentDescription = label, size = SliderSize.Small,
            value = value, valueRange = range, onValueChange = onChange)
    }
}

private fun photoColorFilter(brightness: Float, contrast: Float, saturation: Float): ColorFilter? {
    if (brightness == 0f && contrast == 1f && saturation == 1f) return null
    val offset = (brightness + (1f - contrast) / 2f) * 255f
    val matrix = ColorMatrix().apply {
        setToSaturation(saturation)
        for (row in 0..2) {
            for (column in 0..2) this[row, column] *= contrast
            this[row, 4] = offset
        }
    }
    return ColorFilter.colorMatrix(matrix)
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
private fun StashImage(
    connection: StashConnection, path: String, title: String, modifier: Modifier, fullSize: Boolean = false,
    adjustment: ColorFilter? = null, stereo: Boolean = false, onSettled: () -> Unit = {},
) {
    val context = LocalContext.current
    var image by remember(connection, path) { mutableStateOf<Bitmap?>(null) }
    var loading by remember(connection, path) { mutableStateOf(true) }
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    val settled by rememberUpdatedState(onSettled)
    var depth by remember(image, stereo) { mutableStateOf<ByteArray?>(null) }
    var depthFailed by remember(image, stereo) { mutableStateOf(false) }
    var stereoReady by remember(image, stereo) { mutableStateOf(false) }
    var stereoSurfaceUsed by remember(image) { mutableStateOf(false) }
    LaunchedEffect(connection, path, fullSize) {
        try {
            image = withContext(Dispatchers.IO) { readImage(connection, path, if (fullSize) 2048 else 384) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            image = null
        }
        loading = false
    }
    LaunchedEffect(image, stereo, loading) {
        if (loading) return@LaunchedEffect
        val photo = image
        if (stereo && photo != null) {
            stereoSurfaceUsed = true
            try {
                depth = PhotoDepth.estimate(context.applicationContext, photo)
                return@LaunchedEffect // The first stereo frame starts the slideshow timer.
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                depthFailed = true
            }
        }
        settled()
    }
    LaunchedEffect(depth, stereoReady, depthFailed) {
        if (depth != null && !stereoReady && !depthFailed) {
            delay(5000)
            depthFailed = true
            settled()
        }
    }
    var frame = modifier.background(MaterialTheme.colorScheme.surfaceVariant)
    if (fullSize && !stereo) frame = frame.pointerInput(path) {
        detectTransformGestures { _, pan, zoom, _ ->
            scale = (scale * zoom).coerceIn(1f, 4f)
            val maxX = size.width * (scale - 1f) / 2
            val maxY = size.height * (scale - 1f) / 2
            offset = Offset((offset.x + pan.x).coerceIn(-maxX, maxX), (offset.y + pan.y).coerceIn(-maxY, maxY))
        }
    }
    Box(frame.clipToBounds(), contentAlignment = Alignment.Center) {
        val bitmap = image
        val stereoDepth = depth
        if (bitmap != null && stereoSurfaceUsed) {
            StereoPhoto(bitmap, if (depthFailed) null else stereoDepth, visible = stereoReady && !depthFailed) { okay ->
                stereoReady = okay
                depthFailed = !okay
                settled()
            }
        }
        when {
            stereoReady && !depthFailed -> Unit
            bitmap != null -> Image(bitmap.asImageBitmap(), contentDescription = title.ifBlank { stringResource(R.string.stash_picture) },
                modifier = Modifier.fillMaxSize().graphicsLayer {
                    clip = true
                    scaleX = scale
                    scaleY = scale
                    translationX = offset.x
                    translationY = offset.y
                }, contentScale = if (fullSize) ContentScale.Fit else ContentScale.Crop, colorFilter = adjustment)
            fullSize && loading -> CircularProgressIndicator()
            fullSize -> Text("Could not load picture.")
        }
        if (stereo && bitmap != null && (stereoDepth == null || depthFailed)) {
            val message = when {
                depthFailed -> stringResource(R.string.ai_3d_unavailable_showing_2d)
                !PhotoDepth.installed(context) -> stringResource(R.string.preparing_ai_3d_model)
                else -> stringResource(R.string.preparing_ai_3d)
            }
            Surface(Modifier.align(Alignment.BottomCenter).padding(12.dp), shape = MaterialTheme.shapes.medium) {
                Text(message, Modifier.padding(horizontal = 14.dp, vertical = 8.dp))
            }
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
