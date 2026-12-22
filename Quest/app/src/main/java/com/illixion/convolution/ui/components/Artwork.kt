package com.illixion.convolution.ui.components

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import com.illixion.convolution.data.ArtworkKind
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.data.LibraryItem
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** Keyed by account and artwork version; emptied when the account goes. */
object PosterCache : LruCache<String, Bitmap>(32 * 1024 * 1024) {
    override fun sizeOf(key: String, value: Bitmap) = value.byteCount
}

/**
 * A title's artwork, with its initial while it loads or when it has none. Fills
 * what it is given.
 */
@Composable
fun Artwork(
    library: LibraryApi,
    item: LibraryItem,
    modifier: Modifier = Modifier,
    kind: ArtworkKind = ArtworkKind.Poster,
    maxWidth: Int = 600,
) {
    val request = library.artwork(item, kind, maxWidth)
    val bitmap by produceState<Bitmap?>(null, request?.key) {
        value = request?.let { PosterCache[it.key] }
        if (value == null && request != null) {
            value = library.image(request)?.let { bytes ->
                withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }
            }
            value?.let { PosterCache.put(request.key, it) }
        }
    }
    Surface(modifier, colors = panelColors()) {
        val shown = bitmap
        if (shown != null) {
            Image(shown.asImageBitmap(), contentDescription = null, modifier = Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop)
        } else {
            Text(item.name.take(1).uppercase(), Modifier.align(Alignment.Center),
                style = UiSetTheme.typography.display, color = UiSetTheme.colorScheme.surfaceVariant.content.secondary)
        }
    }
}
