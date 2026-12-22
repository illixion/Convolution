package com.illixion.convolution.quest.depthprobe

import android.content.Context
import android.os.SystemClock
import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.illixion.convolution.quest.depth.DepthModelBuilder
import org.json.JSONObject
import java.io.File

/**
 * The on-device model conversion on the headset: builds every skeleton in the assets from the
 * pushed official weights, then runs each built model on the GPU against its self-test.
 */
class ConvertCheck(private val context: Context, private val report: (JSONObject) -> Unit) {
    private val data = File(context.filesDir, "data")

    private fun millis(since: Long) = (SystemClock.elapsedRealtimeNanos() - since) / 1e6

    private fun skeleton(asset: String) =
        context.assets.open("skeletons/$asset").use { DepthModelBuilder.read(it.buffered()) }

    /** Loads on the GPU, runs the test picture twice; returns the self-test score. */
    private fun score(model: File, skeleton: DepthModelBuilder.Skeleton, row: JSONObject, load: String): Double {
        val options = CompiledModel.Options(Accelerator.GPU)
        options.gpuOptions = CompiledModel.GpuOptions(
            serializationDir = File(context.cacheDir, "built-programs").apply { mkdirs() }.absolutePath,
            modelCacheKey = model.name, serializeProgramCache = true,
        )
        var started = SystemClock.elapsedRealtimeNanos()
        val compiled = CompiledModel.create(model.absolutePath, options)
        row.put(load, millis(started))
        try {
            val inputs = compiled.createInputBuffers()
            val outputs = compiled.createOutputBuffers()
            try {
                inputs[0].writeFloat(DepthModelBuilder.testInput(skeleton))
                compiled.run(inputs, outputs)
                outputs[0].readFloat()   // run() returns before the GPU is done; the read waits for it
                started = SystemClock.elapsedRealtimeNanos()
                compiled.run(inputs, outputs)
                val depth = outputs[0].readFloat()
                row.put("run_ms", millis(started))
                return DepthModelBuilder.selfTestScore(skeleton, depth)
            } finally {
                inputs.forEach { it.close() }; outputs.forEach { it.close() }
            }
        } finally {
            compiled.close()
        }
    }

    fun run() {
        val built = File(context.filesDir, "built").apply { mkdirs() }
        for (asset in context.assets.list("skeletons")!!.sorted()) {
            val row = JSONObject().put("kind", "build").put("skeleton", asset)
            val model = File(built, asset.removeSuffix(".skel") + ".tflite")
            try {
                val skeleton = skeleton(asset)
                val started = SystemClock.elapsedRealtimeNanos()
                DepthModelBuilder.build(skeleton, File(data, "model.safetensors"), model)
                row.put("build_ms", millis(started)).put("bytes", model.length())
                row.put("self_test", score(model, skeleton, row, "load_ms"))
                score(model, skeleton, row, "cached_load_ms")
            } catch (error: Throwable) {
                row.put("error", error.javaClass.simpleName + ": " + error.message?.take(300))
            } finally {
                model.delete()
            }
            report(Device.thermal(context, row))
        }
        // Known to be computed wrongly by the Mac's GPU: does this GPU, and does the self-test see it?
        val unfolded = File(data, "dav2s_392x224_unfolded.tflite")
        if (unfolded.exists()) {
            val row = JSONObject().put("kind", "negative").put("model", unfolded.name)
            try {
                row.put("self_test", score(unfolded, skeleton("dav2s_392x224.skel"), row, "load_ms"))
            } catch (error: Throwable) {
                row.put("error", error.javaClass.simpleName + ": " + error.message?.take(300))
            }
            report(row)
        }
    }
}
