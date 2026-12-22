package com.illixion.convolution.ui.components

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import metavrx.uiset.compose.theme.UiSetTheme
import com.illixion.convolution.ui.theme.flat

/** A server whose images need its sign-in header, such as Stash. */
data class SignedServer(val address: String, val header: Pair<String, String>?)

/** An image on its way. */
sealed interface BitmapLoad {
    data object Loading : BitmapLoad
    data class Loaded(val bitmap: Bitmap) : BitmapLoad
    data object Failed : BitmapLoad
}

object SignedImages {
    private val cache = object : LruCache<String, Bitmap>(32 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap) = value.byteCount
    }

    fun evictAll() = cache.evictAll()

    /** What is held in memory, for Settings. */
    val sizeBytes: Int get() = cache.size()

    /**
     * The image at [url], no larger than [maxSide]. Only the server's own
     * origin is asked, without following redirects, so the header never leaves it.
     */
    fun read(server: SignedServer, url: String, maxSide: Int): Bitmap? {
        if (url.isBlank()) return null
        val key = "${server.address}|$maxSide|$url"
        cache[key]?.let { return it }
        val base = URI(server.address.trimEnd('/') + "/")
        val uri = base.resolve(url)
        fun port(address: URI) = if (address.port != -1) address.port else if (address.scheme == "https") 443 else 80
        if (!uri.scheme.equals(base.scheme, ignoreCase = true) ||
            !uri.host.equals(base.host, ignoreCase = true) || port(uri) != port(base) || uri.userInfo != null) return null

        fun <T> open(decode: (InputStream) -> T): T? {
            val request = uri.toURL().openConnection() as HttpURLConnection
            request.connectTimeout = 8000
            request.readTimeout = 8000
            request.instanceFollowRedirects = false
            server.header?.let { (name, value) -> request.setRequestProperty(name, value) }
            return try {
                if (request.responseCode == HttpURLConnection.HTTP_OK) request.inputStream.use(decode) else null
            } finally {
                request.disconnect()
            }
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > maxSide) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        return open { BitmapFactory.decodeStream(it, null, options) }?.also { cache.put(key, it) }
    }
}

@Composable
fun rememberSignedBitmap(server: SignedServer?, url: String, maxSide: Int): BitmapLoad {
    val load by produceState<BitmapLoad>(BitmapLoad.Loading, server, url, maxSide) {
        value = BitmapLoad.Loading
        value = try {
            server?.let { withContext(Dispatchers.IO) { SignedImages.read(it, url, maxSide) } }
                ?.let(BitmapLoad::Loaded) ?: BitmapLoad.Failed
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            BitmapLoad.Failed
        }
    }
    return load
}

/** A thumbnail or picture from [server]; fills what it is given. */
@Composable
fun SignedImage(
    server: SignedServer?,
    url: String,
    contentDescription: String?,
    modifier: Modifier = Modifier,
    maxSide: Int = 384,
    contentScale: ContentScale = ContentScale.Crop,
    colorFilter: ColorFilter? = null,
) {
    val load = rememberSignedBitmap(server, url, maxSide)
    Box(modifier.background(UiSetTheme.colorScheme.surfaceVariant.container.flat),
        contentAlignment = Alignment.Center) {
        if (load is BitmapLoad.Loaded) {
            Image(load.bitmap.asImageBitmap(), contentDescription, Modifier.fillMaxSize(),
                contentScale = contentScale, colorFilter = colorFilter)
        }
    }
}
