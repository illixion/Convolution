package com.illixion.convolution

import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.util.LruCache
import com.illixion.convolution.data.AI3DState
import com.illixion.convolution.data.AI3DStep
import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.data.DepthSource
import com.illixion.convolution.quest.depth.DepthDownload
import com.illixion.convolution.quest.depth.DepthModel
import com.illixion.convolution.quest.depth.DepthModelBuilder
import com.illixion.convolution.quest.depth.DepthSelection
import com.illixion.convolution.quest.depth.DepthShape
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * A photo's depth: near is 255, far 0, top row first. It has the photo's
 * shape (the model's input without its letterbox), so it covers the photo
 * exactly, and [processor] made it.
 */
class PhotoDepthMap(val width: Int, val height: Int, val bytes: ByteArray, val processor: DepthSelection.Processor)

/** Why a photo stays flat. There is no stand-in depth. */
class PhotoDepthUnavailable(val reason: AI3DUnavailable, cause: Throwable? = null) :
    Exception("AI 3D unavailable: $reason", cause)

/**
 * AI 3D depth for still photos on the headset (docs/plans/quest-ai-3d.md):
 * Depth Anything V2 Small on LiteRT, the official weights downloaded once and
 * built here into a model per input size, run on the GPU when its self-test
 * passes and on the CPU (slower, the same model) when it doesn't. One model is
 * loaded at a time, on one thread; keep it loaded with [open].
 */
internal object PhotoDepth {
    const val MODEL_BYTES = DepthDownload.SIZE
    /** Shown where the app offers the download. */
    const val MODEL_CREDIT = "Depth Anything V2 Small (Apache-2.0)"

    private const val TAG = "ConvolutionPhotoDepth"
    private const val PREFERENCES = "ai3d"
    private const val CPU_THREADS = 4
    /** How long an unused model stays loaded without an [open] session, and after the last one closes. */
    private const val IDLE_MS = 60_000L
    private const val CLOSED_MS = 3_000L
    /** Free space wanted before a download (the weights and one built model, 99 MB each) and a build. */
    private const val DOWNLOAD_SPACE = 260L * 1024 * 1024
    private const val BUILD_SPACE = 130L * 1024 * 1024

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val modelThread = Executors.newSingleThreadExecutor { Thread(it, "photo-depth") }.asCoroutineDispatcher()
    private val gate = Mutex()
    private val cache = LruCache<String, PhotoDepthMap>(12)
    private val downloaded = MutableStateFlow(0f)

    private var download: Deferred<Unit>? = null          // guarded by this
    private var sessions = 0                              // guarded by this
    private var release: Job? = null                      // guarded by this
    private var loaded: Loaded? = null                    // guarded by gate
    private var gpuFailed = false                         // guarded by gate; for this process

    private class Loaded(val shape: DepthShape, val choice: DepthSelection.Choice)

    private fun directory(context: Context) = File(context.filesDir, "ai3d")
    private fun weightsFile(context: Context) = File(directory(context), "depth-anything-v2-small-${DepthDownload.REVISION}.safetensors")
    /** Built models and GPU programs: cheap to make again, so the system may purge them. */
    private fun builtDirectory(context: Context) = File(context.cacheDir, "ai3d")

    /** Whether the model has been downloaded. */
    fun installed(context: Context) = weightsFile(context).length() == DepthDownload.SIZE

    /** [AI3DState.Off] when a photo can be turned 3D, [AI3DUnavailable.ModelNotInstalled] before the download. */
    fun availability(context: Context): AI3DState =
        if (installed(context)) AI3DState.Off else AI3DState.Unavailable(AI3DUnavailable.ModelNotInstalled)

    /**
     * Keeps the model loaded until the returned session is closed. Hold one
     * while a viewer or slideshow shows 3D; without one the model is
     * unloaded after a minute.
     */
    fun open(): Closeable {
        synchronized(this) {
            sessions++
            release?.cancel()
            release = null
        }
        val closed = AtomicBoolean()
        return Closeable {
            if (closed.compareAndSet(false, true)) synchronized(this) {
                if (--sessions == 0) releaseAfter(CLOSED_MS)
            }
        }
    }

    /**
     * The photo's depth, downloading and loading the model first when needed.
     * [onProgress] hears each step on the caller's dispatcher. Cancelling stops
     * waiting but not a download already started. Throws
     * [PhotoDepthUnavailable].
     */
    suspend fun estimate(context: Context, photo: Bitmap,
                         onProgress: (AI3DState.Preparing) -> Unit = {}): PhotoDepthMap = coroutineScope {
        val step = MutableStateFlow<AI3DState.Preparing?>(null)
        val forward = launch { step.filterNotNull().collect { onProgress(it) } }
        try {
            estimate(context.applicationContext, photo, step)
        } finally {
            forward.cancel()
        }
    }

    /** Downloads the model without estimating anything, for Settings. */
    suspend fun install(context: Context, onProgress: (AI3DState.Preparing) -> Unit = {}) = coroutineScope {
        val step = MutableStateFlow<AI3DState.Preparing?>(null)
        val forward = launch { step.filterNotNull().collect { onProgress(it) } }
        try {
            weights(context.applicationContext, step)
        } finally {
            forward.cancel()
        }
        Unit
    }

    /** Deletes the downloaded and built model files; AI 3D then asks to download again. */
    suspend fun remove(context: Context) {
        synchronized(this) { download?.cancel(); download = null }
        gate.withLock {
            withContext(modelThread) {
                unload()
                directory(context).deleteRecursively()
                builtDirectory(context).deleteRecursively()
                context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).edit().clear().apply()
            }
        }
        cache.evictAll()
    }

    fun uploadDepth(map: PhotoDepthMap): AnalysisTrackStream.Depth {
        val buffer = ByteBuffer.allocateDirect(map.bytes.size).apply { put(map.bytes); rewind() }
        return AnalysisTrackStream.Depth(map.width, map.height, 1f / 255, 0f, buffer)
    }

    private suspend fun estimate(context: Context, photo: Bitmap,
                                 step: MutableStateFlow<AI3DState.Preparing?>): PhotoDepthMap {
        val shape = DepthShape.forPicture(photo.width, photo.height)
        val content = shape.content(photo.width, photo.height)
        val (pixels, key) = withContext(Dispatchers.Default) {
            val pixels = contentPixels(photo, content)
            pixels to "${shape.name}:${content.width}x${content.height}:${digest(pixels)}"
        }
        cache[key]?.let {
            Log.d(TAG, "depth_cache_hit")
            return it
        }
        val weights = weights(context, step)
        try {
            return gate.withLock {
                synchronized(this) { release?.cancel(); release = null }
                cache[key] ?: withContext(modelThread) {
                    infer(context, weights, shape, content, pixels, step).also { cache.put(key, it) }
                }
            }
        } finally {
            synchronized(this) { if (sessions == 0) releaseAfter(IDLE_MS) }
        }
    }

    /** Unloads the model after [millis] unless a session opens or a photo needs it first. */
    private fun releaseAfter(millis: Long) = synchronized(this) {
        release?.cancel()
        release = scope.launch {
            delay(millis)
            gate.withLock {
                if (synchronized(this@PhotoDepth) { sessions > 0 }) return@withLock
                withContext(modelThread) { unload() }
                Log.i(TAG, "model_unloaded")
            }
        }
    }

    private fun preparing(step: AI3DStep, fraction: Float? = null) =
        AI3DState.Preparing(DepthSource.OnDevice, step, fraction)

    /** The weights, downloading them first. The download is shared and outlives the caller. */
    private suspend fun weights(context: Context, step: MutableStateFlow<AI3DState.Preparing?>): File {
        val file = weightsFile(context)
        // The community export the app used before LiteRT 2.5.0.
        context.filesDir.listFiles { old -> old.name.startsWith("photo-depth-") }?.forEach { it.delete() }
        if (installed(context)) return file
        val job = synchronized(this) {
            download?.takeIf { it.isActive } ?: run {
                downloaded.value = 0f
                scope.async { fetch(context, file) }.also { download = it }
            }
        }
        coroutineScope {
            val watch = launch { downloaded.collect { step.value = preparing(AI3DStep.DownloadingModel, it) } }
            try {
                job.await()
            } catch (cancelled: CancellationException) {
                // [remove] stopped the shared download; our own cancellation still passes through.
                currentCoroutineContext().ensureActive()
                throw PhotoDepthUnavailable(AI3DUnavailable.ModelNotInstalled, cancelled)
            } finally {
                watch.cancel()
            }
        }
        return file
    }

    private fun CoroutineScope.fetch(context: Context, file: File) {
        val folder = file.parentFile!!.apply { mkdirs() }
        if (folder.usableSpace < DOWNLOAD_SPACE) throw PhotoDepthUnavailable(AI3DUnavailable.NotEnoughSpace)
        // Debug builds may point at a copy of the same pinned file (the size and checksum still apply).
        val override = File(folder, "model-url").takeIf { BuildConfig.DEBUG && it.isFile }?.readText()?.trim()
        try {
            DepthDownload.fetch(override ?: DepthDownload.URL_PINNED, DepthDownload.SIZE, DepthDownload.SHA256, file,
                { downloaded.value = it }, { !isActive })
        } catch (error: IOException) {
            Log.w(TAG, "model_download_failed", error)
            throw PhotoDepthUnavailable(if (folder.usableSpace < DepthDownload.SIZE) AI3DUnavailable.NotEnoughSpace
                else AI3DUnavailable.DownloadFailed, error)
        }
        Log.i(TAG, "model_downloaded")
    }

    /** On [modelThread], under [gate]. */
    private fun infer(context: Context, weights: File, shape: DepthShape, content: DepthShape.Content,
                      pixels: IntArray, step: MutableStateFlow<AI3DState.Preparing?>): PhotoDepthMap {
        val input = shape.input(content, pixels)
        var model = model(context, weights, shape, step)
        step.value = preparing(AI3DStep.EstimatingDepth)
        val started = SystemClock.elapsedRealtime()
        val depth = try {
            shape.depth(content, model.choice.runner.run(input))
        } catch (error: Exception) {
            Log.w(TAG, "inference_failed processor=${model.choice.processor}", error)
            if (model.choice.processor != DepthSelection.Processor.GPU) {
                throw PhotoDepthUnavailable(AI3DUnavailable.Failed, error)
            }
            // The GPU passed its self-test but fails now: the CPU runs the same model. If the CPU
            // can't either, the photo is at fault and the next one gets the GPU again.
            gpuFailed = true
            unload()
            model = model(context, weights, shape, step)
            step.value = preparing(AI3DStep.EstimatingDepth)
            try {
                shape.depth(content, model.choice.runner.run(input))
            } catch (again: Exception) {
                gpuFailed = false
                unload()
                throw PhotoDepthUnavailable(AI3DUnavailable.Failed, again)
            }
        }
        Log.i(TAG, "ready processor=${model.choice.processor} shape=${shape.width}x${shape.height} " +
            "elapsed_ms=${SystemClock.elapsedRealtime() - started}")
        return PhotoDepthMap(content.width, content.height, depth, model.choice.processor)
    }

    /** The loaded model for [shape], building and self-testing it when needed. */
    private fun model(context: Context, weights: File, shape: DepthShape,
                      step: MutableStateFlow<AI3DState.Preparing?>): Loaded {
        loaded?.let { if (it.shape == shape) return it }
        unload()
        step.value = preparing(AI3DStep.LoadingModel)
        val started = SystemClock.elapsedRealtime()
        val skeleton = try {
            context.assets.open(shape.skeleton()).use { DepthModelBuilder.read(it.buffered()) }
        } catch (error: IOException) {
            throw PhotoDepthUnavailable(AI3DUnavailable.Failed, error)
        }
        val folder = builtDirectory(context)
        val file = File(folder, "${skeleton.name}.tflite")
        val fresh = file.length() != skeleton.modelSize()
        if (fresh) build(skeleton, weights, file)

        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        val recordKey = "selftest/${skeleton.name}/${skeleton.modelSha()}"
        val build = "${context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode}/${Build.FINGERPRINT}"
        val saved = preferences.getString(recordKey, null)
        val record = if (!fresh && saved?.substringBefore('|') == build) {
            DepthSelection.Record.decode(saved.substringAfter('|'))
        } else {
            DepthSelection.Record()
        }
        val loader = DepthSelection.Loader { processor ->
            DepthModel.load(file, processor, File(folder, "gpu"), skeleton.name, CPU_THREADS).also {
                Log.i(TAG, "model_loaded processor=$processor fully_accelerated=${it.fullyAccelerated()}")
            }
        }
        val choice = try {
            DepthSelection.open(loader, skeleton, record, !gpuFailed)
        } catch (error: Exception) {
            Log.e(TAG, "model_unusable", error)
            file.delete()
            throw PhotoDepthUnavailable(AI3DUnavailable.Failed, error)
        }
        preferences.edit().putString(recordKey, "$build|${record.encode()}").apply()
        choice.gpuProblem?.let { Log.w(TAG, "gpu_not_used: $it") }
        Log.i(TAG, "model_ready processor=${choice.processor} shape=${shape.width}x${shape.height} " +
            "self_test=${if (choice.score.isNaN()) "earlier" else choice.score.toString()} built=$fresh " +
            "elapsed_ms=${SystemClock.elapsedRealtime() - started}")
        return Loaded(shape, choice).also { loaded = it }
    }

    private fun build(skeleton: DepthModelBuilder.Skeleton, weights: File, file: File) {
        val folder = file.parentFile!!.apply { mkdirs() }
        if (folder.usableSpace < BUILD_SPACE) throw PhotoDepthUnavailable(AI3DUnavailable.NotEnoughSpace)
        val started = SystemClock.elapsedRealtime()
        try {
            DepthModelBuilder.build(skeleton, weights, file)
        } catch (wrong: DepthModelBuilder.WrongWeights) {
            // Damaged on disk: drop it, so AI 3D offers the download again.
            weights.delete()
            throw PhotoDepthUnavailable(AI3DUnavailable.ModelNotInstalled, wrong)
        } catch (error: IOException) {
            throw PhotoDepthUnavailable(if (folder.usableSpace < BUILD_SPACE) AI3DUnavailable.NotEnoughSpace
                else AI3DUnavailable.Failed, error)
        }
        Log.i(TAG, "model_built ${skeleton.name} elapsed_ms=${SystemClock.elapsedRealtime() - started}")
    }

    private fun unload() {
        loaded?.choice?.runner?.close()
        loaded = null
    }

    /** The photo scaled to the size it takes in the model's input. */
    private fun contentPixels(photo: Bitmap, content: DepthShape.Content): IntArray {
        var image = photo
        // Halving first keeps a large photo from aliasing: a bilinear half is an exact box filter.
        while (image.width >= content.width * 2 && image.height >= content.height * 2) {
            val half = Bitmap.createScaledBitmap(image, image.width / 2, image.height / 2, true)
            if (image !== photo) image.recycle()
            image = half
        }
        val scaled = Bitmap.createScaledBitmap(image, content.width, content.height, true)
        if (image !== photo && image !== scaled) image.recycle()
        val pixels = IntArray(content.width * content.height)
        scaled.getPixels(pixels, 0, content.width, 0, 0, content.width, content.height)
        if (scaled !== photo) scaled.recycle()
        return pixels
    }

    private fun digest(pixels: IntArray): String {
        val bytes = ByteBuffer.allocate(pixels.size * Int.SIZE_BYTES)
        bytes.asIntBuffer().put(pixels)
        return MessageDigest.getInstance("SHA-256").digest(bytes.array()).joinToString("") { "%02x".format(it) }
    }
}
