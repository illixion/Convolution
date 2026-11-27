package com.illixion.convolution

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import android.util.LruCache
import java.io.File
import java.io.IOException
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.GpuDelegate

/** Local relative depth for still images. All work and disk access stay off the UI thread. */
internal object PhotoDepth {
    private const val WIDTH = 686
    private const val HEIGHT = 518
    private const val PIXELS = WIDTH * HEIGHT
    private const val MODEL_SIZE = 99530468L
    private const val MODEL_SHA = "651415f1774e02d06de946eccf2e6dbbc5f499a9e932d9de7ada3d59637d2e8e"
    private const val MODEL_URL = "https://huggingface.co/litert-community/depth-anything-v2-small/resolve/" +
        "3bcf9458f0491af76e60346ab3cd2d2cd4bbc566/tflite/depth_anything_v2_small.tflite"
    private val means = floatArrayOf(0.485f, 0.456f, 0.406f)
    private val deviations = floatArrayOf(0.229f, 0.224f, 0.225f)
    private val gate = Mutex()
    private val cache = LruCache<String, ByteArray>(12)
    private var gpuAvailable = true

    private fun modelFile(context: Context) = File(context.filesDir, "photo-depth-$MODEL_SHA.tflite")

    fun installed(context: Context) = modelFile(context).isFile

    suspend fun estimate(context: Context, photo: Bitmap): ByteArray =
        gate.withLock {
            withContext(Dispatchers.IO) {
                val model = modelFile(context)
                if (!model.isFile) downloadModel(model)
                val resized = Bitmap.createScaledBitmap(photo, WIDTH, HEIGHT, true)
                val pixels = IntArray(PIXELS)
                resized.getPixels(pixels, 0, WIDTH, 0, 0, WIDTH, HEIGHT)
                if (resized !== photo) resized.recycle()
                val pixelsBuffer = ByteBuffer.allocate(PIXELS * Int.SIZE_BYTES)
                pixelsBuffer.asIntBuffer().put(pixels)
                val key = MessageDigest.getInstance("SHA-256").digest(pixelsBuffer.array()).toHex()
                cache[key]?.let {
                    Log.d("ConvolutionPhotoDepth", "depth_cache_hit")
                    return@withContext it
                }
                val input = ByteBuffer.allocateDirect(3 * PIXELS * Float.SIZE_BYTES).order(ByteOrder.nativeOrder())
                for (channel in 0..2) {
                    val shift = 16 - channel * 8
                    for (pixel in pixels) {
                        val component = (pixel shr shift and 255) / 255f
                        input.putFloat((component - means[channel]) / deviations[channel])
                    }
                }
                val depth = if (gpuAvailable) {
                    try {
                        infer(model, input, gpu = true)
                    } catch (error: IllegalArgumentException) {
                        gpuAvailable = false
                        Log.i("ConvolutionPhotoDepth", "gpu_delegate_rejected_model")
                        infer(model, input, gpu = false)
                    } catch (error: IllegalStateException) {
                        gpuAvailable = false
                        Log.i("ConvolutionPhotoDepth", "gpu_delegate_unavailable")
                        infer(model, input, gpu = false)
                    }
                } else {
                    infer(model, input, gpu = false)
                }
                cache.put(key, depth)
                depth
            }
        }

    fun uploadDepth(bytes: ByteArray): AnalysisTrackStream.Depth {
        val buffer = ByteBuffer.allocateDirect(bytes.size).apply { put(bytes); rewind() }
        return AnalysisTrackStream.Depth(WIDTH, HEIGHT, 1f / 255, 0f, buffer)
    }

    private fun infer(model: File, input: ByteBuffer, gpu: Boolean): ByteArray {
        val started = SystemClock.elapsedRealtime()
        val options = Interpreter.Options().setNumThreads(4).setUseXNNPACK(!gpu)
        val delegate = if (gpu) GpuDelegate() else null
        try {
            if (delegate != null) options.addDelegate(delegate)
            val output = ByteBuffer.allocateDirect(PIXELS * Float.SIZE_BYTES).order(ByteOrder.nativeOrder())
            Interpreter(model, options).use { interpreter ->
                input.rewind()
                interpreter.run(input, output)
            }
            output.rewind()
            val values = output.asFloatBuffer()
            var low = Float.POSITIVE_INFINITY
            var high = Float.NEGATIVE_INFINITY
            for (i in 0 until PIXELS) {
                val value = values[i]
                require(value.isFinite()) { "Non-finite depth" }
                low = minOf(low, value)
                high = maxOf(high, value)
            }
            require(high > low) { "No depth variation" }
            val result = ByteArray(PIXELS) { ((values[it] - low) / (high - low) * 255).roundToInt().toByte() }
            Log.i("ConvolutionPhotoDepth", "ready gpu_requested=$gpu elapsed_ms=${SystemClock.elapsedRealtime() - started}")
            return result
        } finally {
            delegate?.close()
        }
    }

    private suspend fun downloadModel(destination: File) {
        val temporary = File(destination.parentFile, "${destination.name}.partial")
        val request = URL(MODEL_URL).openConnection().apply {
            connectTimeout = 15_000
            readTimeout = 30_000
        }
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            request.getInputStream().use { source ->
                temporary.outputStream().use { target ->
                    val buffer = ByteArray(128 * 1024)
                    var total = 0L
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val read = source.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MODEL_SIZE) throw IOException("Depth model exceeds expected size")
                        digest.update(buffer, 0, read)
                        target.write(buffer, 0, read)
                    }
                }
            }
            if (digest.digest().toHex() != MODEL_SHA || !temporary.renameTo(destination)) {
                throw IOException("Could not verify or install depth model")
            }
        } finally {
            temporary.delete()
            (request as? java.net.HttpURLConnection)?.disconnect()
        }
    }

    private fun ByteArray.toHex() = joinToString("") { "%02x".format(it.toInt() and 255) }
}
