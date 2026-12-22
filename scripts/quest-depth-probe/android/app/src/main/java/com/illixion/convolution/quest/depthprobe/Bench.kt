package com.illixion.convolution.quest.depthprobe

import android.content.Context
import android.os.Bundle
import android.os.SystemClock
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.sqrt

class Bench(private val context: Context, private val extras: Bundle, private val report: (JSONObject) -> Unit) {
    private val data = File(context.filesDir, "data")

    private class Model(val name: String, val input: FloatArray, val reference: FloatArray)

    private fun models(): List<Model> {
        val wanted = extras.getString("models")?.split(',')
        val manifest = JSONArray(File(data, "manifest.json").readText())
        return (0 until manifest.length()).map { manifest.getJSONObject(it).getString("name") }
            .filter { wanted == null || it in wanted }
            .map { Model(it, floats(File(data, it + ".in.f32")), floats(File(data, it + ".ref.f32"))) }
    }

    private fun floats(file: File): FloatArray {
        val bytes = file.readBytes()
        val out = FloatArray(bytes.size / 4)
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(out)
        return out
    }

    private fun options(accel: String, name: String): CompiledModel.Options {
        val options = CompiledModel.Options(if (accel == "cpu") Accelerator.CPU else Accelerator.GPU)
        if (accel == "gpu") {
            val priority = CompiledModel.GpuOptions.Priority.valueOf((extras.getString("priority") ?: "default").uppercase())
            val precision = CompiledModel.GpuOptions.Precision.valueOf((extras.getString("precision") ?: "default").uppercase())
            val cache = File(context.cacheDir, "gpu-programs").apply { mkdirs() }
            options.gpuOptions = CompiledModel.GpuOptions(
                precision = precision, priority = priority,
                serializationDir = cache.absolutePath, modelCacheKey = name, serializeProgramCache = true,
            )
        }
        return options
    }

    private class Session(val model: CompiledModel, val inputs: List<TensorBuffer>, val outputs: List<TensorBuffer>) : AutoCloseable {
        fun run(input: FloatArray): FloatArray {
            inputs[0].writeFloat(input)
            model.run(inputs, outputs)
            return outputs[0].readFloat()
        }
        override fun close() {
            inputs.forEach { it.close() }; outputs.forEach { it.close() }; model.close()
        }
    }

    private fun open(model: Model, accel: String): Session {
        val compiled = CompiledModel.create(File(data, model.name + ".tflite").absolutePath, options(accel, model.name))
        return Session(compiled, compiled.createInputBuffers(), compiled.createOutputBuffers())
    }

    /** Pearson correlation and error after a least-squares scale and shift, as a share of the reference's range. */
    private fun compare(out: FloatArray, reference: FloatArray, row: JSONObject) {
        var n = 0; var sa = 0.0; var sr = 0.0; var saa = 0.0; var srr = 0.0; var sar = 0.0
        var low = Double.MAX_VALUE; var high = -Double.MAX_VALUE
        for (i in reference.indices) {
            val a = out[i].toDouble(); val r = reference[i].toDouble()
            if (!a.isFinite()) { row.put("nonfinite", true); return }
            n++; sa += a; sr += r; saa += a * a; srr += r * r; sar += a * r
            low = minOf(low, r); high = maxOf(high, r)
        }
        val cov = sar / n - (sa / n) * (sr / n)
        val va = saa / n - (sa / n) * (sa / n); val vr = srr / n - (sr / n) * (sr / n)
        val scale = cov / va; val shift = sr / n - scale * sa / n
        val errors = DoubleArray(n) { abs(scale * out[it] + shift - reference[it]) / (high - low) }
        row.put("corr", cov / sqrt(va * vr)).put("mae_pct", errors.average() * 100)
        errors.sort()
        row.put("p99_pct", errors[(n * 99) / 100] * 100)
    }

    private fun percentile(sorted: DoubleArray, p: Double) = sorted[((sorted.size - 1) * p).toInt()]

    fun bench() {
        val runs = extras.getString("runs")?.toInt() ?: 20
        val accels = (extras.getString("accel") ?: "gpu").split(',')
        for (model in models()) for (accel in accels) {
            val row = JSONObject().put("kind", "bench").put("model", model.name).put("accel", accel)
                .put("precision", extras.getString("precision") ?: "default").put("priority", extras.getString("priority") ?: "default")
            try {
                var started = SystemClock.elapsedRealtimeNanos()
                open(model, accel).use { session ->
                    row.put("create_ms", (SystemClock.elapsedRealtimeNanos() - started) / 1e6)
                    row.put("fully_accelerated", session.model.isFullyAccelerated())
                    var out = FloatArray(0)
                    started = SystemClock.elapsedRealtimeNanos()
                    out = session.run(model.input)
                    row.put("first_ms", (SystemClock.elapsedRealtimeNanos() - started) / 1e6)
                    val count = if (accel == "cpu") minOf(runs, 3) else runs
                    val times = DoubleArray(count) {
                        val t = SystemClock.elapsedRealtimeNanos()
                        out = session.run(model.input)
                        (SystemClock.elapsedRealtimeNanos() - t) / 1e6
                    }
                    times.sort()
                    row.put("runs", count).put("p50_ms", percentile(times, 0.5)).put("p90_ms", percentile(times, 0.9))
                        .put("max_ms", times.last())
                    compare(out, model.reference, row)
                }
            } catch (error: Throwable) {
                row.put("error", error.javaClass.simpleName + ": " + error.message?.take(300))
            }
            report(Device.thermal(context, row))
        }
    }

    /** Keeps one model busy for minutes=N, optionally paced to fps and beside the stereo warp load. */
    fun sustain() {
        val model = models().first()
        val accel = extras.getString("accel") ?: "gpu"
        val minutes = extras.getString("minutes")?.toDouble() ?: 5.0
        val fps = extras.getString("fps")?.toDouble() ?: 0.0
        val hz = extras.getString("warphz")?.toDouble() ?: 72.0
        val load = if (extras.getString("load") == "true") WarpLoad(context, floats(File(data, model.name + ".ref.f32")),
            model.name.substringAfter('_').substringBefore('x').toInt(), model.name.substringAfter('x').toInt(), hz) else null
        open(model, accel).use { session ->
            session.run(model.input)
            load?.start()
            report(Device.thermal(context, JSONObject().put("kind", "sustain_start").put("model", model.name)
                .put("accel", accel).put("fps", fps).put("load", load != null).put("warphz", hz)
                .put("priority", extras.getString("priority") ?: "default")))
            val start = SystemClock.elapsedRealtimeNanos()
            var window = start; var total = 0
            val times = ArrayList<Double>(2000)
            var next = start
            while (SystemClock.elapsedRealtimeNanos() - start < minutes * 60e9) {
                if (fps > 0) {
                    val wait = next - SystemClock.elapsedRealtimeNanos()
                    if (wait > 0) Thread.sleep(wait / 1_000_000, (wait % 1_000_000).toInt())
                    next = maxOf(next + (1e9 / fps).toLong(), SystemClock.elapsedRealtimeNanos())
                }
                val t = SystemClock.elapsedRealtimeNanos()
                session.run(model.input)
                val now = SystemClock.elapsedRealtimeNanos()
                times.add((now - t) / 1e6); total++
                if (now - window >= 10e9) {
                    val sorted = times.toDoubleArray().apply { sort() }
                    val row = JSONObject().put("kind", "sustain").put("t_s", ((now - start) / 1e9).toInt())
                        .put("maps_per_s", times.size / ((now - window) / 1e9)).put("p50_ms", percentile(sorted, 0.5))
                        .put("p90_ms", percentile(sorted, 0.9)).put("max_ms", sorted.last())
                    load?.takeStats(row)
                    report(Device.thermal(context, row))
                    times.clear(); window = now
                }
            }
            val seconds = (SystemClock.elapsedRealtimeNanos() - start) / 1e9
            report(Device.thermal(context, JSONObject().put("kind", "sustain_end").put("maps", total).put("maps_per_s", total / seconds)))
            load?.stop()
        }
    }
}
