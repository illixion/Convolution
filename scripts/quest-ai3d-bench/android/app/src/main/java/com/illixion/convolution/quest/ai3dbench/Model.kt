package com.illixion.convolution.quest.ai3dbench

import com.google.ai.edge.litert.Accelerator
import com.google.ai.edge.litert.CompiledModel
import com.google.ai.edge.litert.TensorBuffer
import java.io.File

/**
 * A depth model loaded as Quest/depth's DepthModel loads it (GPU, low priority, cached programs);
 * the priority can be changed here to compare.
 */
class Model(file: File, cache: File, key: String, accel: String, priority: String) : AutoCloseable {
    val compiled: CompiledModel
    private val inputs: List<TensorBuffer>
    private val outputs: List<TensorBuffer>

    init {
        val options = CompiledModel.Options(if (accel == "cpu") Accelerator.CPU else Accelerator.GPU)
        if (accel == "gpu") {
            cache.mkdirs()
            options.gpuOptions = CompiledModel.GpuOptions(
                priority = CompiledModel.GpuOptions.Priority.valueOf(priority.uppercase()),
                serializationDir = cache.absolutePath, modelCacheKey = key, serializeProgramCache = true,
            )
        }
        compiled = CompiledModel.create(file.absolutePath, options)
        inputs = compiled.createInputBuffers()
        outputs = compiled.createOutputBuffers()
    }

    /** Uploads, runs and reads back; the read waits for the GPU, so this is the whole time. */
    fun run(input: FloatArray): FloatArray {
        inputs[0].writeFloat(input)
        compiled.run(inputs, outputs)
        return outputs[0].readFloat()
    }

    override fun close() {
        inputs.forEach { it.close() }
        outputs.forEach { it.close() }
        compiled.close()
    }
}
