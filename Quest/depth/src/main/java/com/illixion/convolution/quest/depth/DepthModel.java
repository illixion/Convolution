package com.illixion.convolution.quest.depth;

import com.google.ai.edge.litert.Accelerator;
import com.google.ai.edge.litert.CompiledModel;
import com.google.ai.edge.litert.LiteRtException;
import com.google.ai.edge.litert.TensorBuffer;
import java.io.File;
import java.util.List;

/**
 * A built depth model loaded by LiteRT. Use it from one thread. The GPU runs at low priority, so
 * a render loop is not starved while a depth map is made, and keeps its compiled programs in
 * `programCache`, which takes the next load from seconds to about half a second.
 */
public final class DepthModel implements DepthSelection.Runner {
    private final CompiledModel model;
    private final List<TensorBuffer> inputs, outputs;

    private DepthModel(CompiledModel model) throws LiteRtException {
        this.model = model;
        inputs = model.createInputBuffers();
        outputs = model.createOutputBuffers();
    }

    public static DepthModel load(File file, DepthSelection.Processor processor, File programCache, String cacheKey,
                                  int cpuThreads) throws LiteRtException {
        CompiledModel.Options options;
        if (processor == DepthSelection.Processor.GPU) {
            options = new CompiledModel.Options(Accelerator.GPU);
            programCache.mkdirs();
            options.setGpuOptions(new CompiledModel.GpuOptions(null, null, null, null, null, null,
                programCache.getAbsolutePath(), cacheKey, Boolean.TRUE, null, null, null, null,
                CompiledModel.GpuOptions.Priority.LOW, null));
        } else {
            options = new CompiledModel.Options(Accelerator.CPU);
            options.setCpuOptions(new CompiledModel.CpuOptions(cpuThreads, null, null));
        }
        CompiledModel model = CompiledModel.create(file.getAbsolutePath(), options);
        try {
            return new DepthModel(model);
        } catch (LiteRtException error) {
            model.close();
            throw error;
        }
    }

    /** Whether every operation runs on the accelerator asked for (for the log). */
    public boolean fullyAccelerated() {
        try {
            return model.isFullyAccelerated();
        } catch (LiteRtException error) {
            return false;
        }
    }

    @Override public float[] run(float[] input) throws LiteRtException {
        inputs.get(0).writeFloat(input);
        model.run(inputs, outputs);
        return outputs.get(0).readFloat();   // waits for the GPU
    }

    @Override public void close() {
        for (TensorBuffer buffer : inputs) buffer.close();
        for (TensorBuffer buffer : outputs) buffer.close();
        model.close();
    }
}
