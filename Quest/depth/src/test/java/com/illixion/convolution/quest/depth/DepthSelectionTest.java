package com.illixion.convolution.quest.depth;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import java.util.ArrayList;
import java.util.List;
import org.junit.Test;

public class DepthSelectionTest {
    private static final int SIDE = 32;

    /** A skeleton whose "PyTorch depth" is a ramp, as 16 x 16 block means. */
    private static DepthModelBuilder.Skeleton skeleton() {
        DepthModelBuilder.Skeleton s = new DepthModelBuilder.Skeleton();
        s.width = SIDE;
        s.height = SIDE;
        s.golden = new double[256];
        for (int r = 0; r < 16; r++) for (int c = 0; c < 16; c++) s.golden[r * 16 + c] = r * 2 + c;
        return s;
    }

    /** The depth whose block means are the golden ones. */
    private static float[] right() {
        float[] depth = new float[SIDE * SIDE];
        for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++) depth[y * SIDE + x] = (y / 2) * 2 + x / 2;
        return depth;
    }

    private static float[] garbage() {
        float[] depth = new float[SIDE * SIDE];
        for (int i = 0; i < depth.length; i++) depth[i] = (i * 7919) % 101;
        return depth;
    }

    private static class Fake implements DepthSelection.Runner {
        final float[] output;
        final Exception failure;
        int runs, closed;
        Fake(float[] output, Exception failure) {
            this.output = output;
            this.failure = failure;
        }
        @Override public float[] run(float[] input) throws Exception {
            runs++;
            if (failure != null) throw failure;
            return output;
        }
        @Override public void close() { closed++; }
    }

    private static class Loader implements DepthSelection.Loader {
        Fake gpu, cpu;
        Exception gpuLoadFailure;
        final List<DepthSelection.Processor> loads = new ArrayList<>();
        @Override public DepthSelection.Runner load(DepthSelection.Processor processor) throws Exception {
            loads.add(processor);
            if (processor == DepthSelection.Processor.GPU) {
                if (gpuLoadFailure != null) throw gpuLoadFailure;
                return gpu;
            }
            return cpu;
        }
    }

    @Test public void selfTestMaths() {
        DepthModelBuilder.Skeleton s = skeleton();
        assertEquals(1.0, DepthModelBuilder.selfTestScore(s, right()), 1e-9);
        float[] scaled = right();
        for (int i = 0; i < scaled.length; i++) scaled[i] = scaled[i] * 3 + 100;   // relative depth: scale and shift don't count
        assertEquals(1.0, DepthModelBuilder.selfTestScore(s, scaled), 1e-6);
        float[] inverted = right();
        for (int i = 0; i < inverted.length; i++) inverted[i] = -inverted[i];
        assertEquals(-1.0, DepthModelBuilder.selfTestScore(s, inverted), 1e-9);
        assertEquals(0, DepthModelBuilder.selfTestScore(s, new float[SIDE * SIDE]), 0);
        assertTrue(Math.abs(DepthModelBuilder.selfTestScore(s, garbage())) < 0.9);
    }

    @Test public void aPassingGpuIsUsedAndNotTestedAgain() throws Exception {
        Loader loader = new Loader();
        loader.gpu = new Fake(right(), null);
        DepthSelection.Record record = new DepthSelection.Record();
        DepthSelection.Choice choice = DepthSelection.open(loader, skeleton(), record, true);
        assertEquals(DepthSelection.Processor.GPU, choice.processor);
        assertEquals(1.0, choice.score, 1e-9);
        assertTrue(record.gpuPassed);
        choice = DepthSelection.open(loader, skeleton(), record, true);
        assertTrue(Double.isNaN(choice.score));
        assertEquals(1, loader.gpu.runs);
    }

    @Test public void aGpuThatComputesWronglyFallsBackToTheCpuAndIsRemembered() throws Exception {
        Loader loader = new Loader();
        loader.gpu = new Fake(garbage(), null);
        loader.cpu = new Fake(right(), null);
        DepthSelection.Record record = new DepthSelection.Record();
        DepthSelection.Choice choice = DepthSelection.open(loader, skeleton(), record, true);
        assertEquals(DepthSelection.Processor.CPU, choice.processor);
        assertTrue(choice.gpuProblem.startsWith("self-test score"));
        assertTrue(record.gpuWrong);
        assertTrue(record.cpuPassed);
        assertEquals(1, loader.gpu.closed);
        loader.loads.clear();
        DepthSelection.open(loader, skeleton(), DepthSelection.Record.decode(record.encode()), true);
        assertEquals(List.of(DepthSelection.Processor.CPU), loader.loads);
        assertEquals(1, loader.cpu.runs);
    }

    @Test public void aGpuThatFailsToLoadOrRunIsNotRemembered() throws Exception {
        Loader loader = new Loader();
        loader.gpuLoadFailure = new Exception("no OpenCL");
        loader.cpu = new Fake(right(), null);
        DepthSelection.Record record = new DepthSelection.Record();
        DepthSelection.Choice choice = DepthSelection.open(loader, skeleton(), record, true);
        assertEquals(DepthSelection.Processor.CPU, choice.processor);
        assertEquals("no OpenCL", choice.gpuProblem);
        assertFalse(record.gpuWrong);
        assertFalse(record.gpuPassed);

        loader = new Loader();
        loader.gpu = new Fake(null, new Exception("device lost"));
        loader.cpu = new Fake(right(), null);
        choice = DepthSelection.open(loader, skeleton(), new DepthSelection.Record(), true);
        assertEquals("device lost", choice.gpuProblem);
        assertEquals(1, loader.gpu.closed);
    }

    @Test public void theGpuCanBeRuledOut() throws Exception {
        Loader loader = new Loader();
        loader.cpu = new Fake(right(), null);
        DepthSelection.Record record = new DepthSelection.Record();
        record.gpuPassed = true;
        DepthSelection.open(loader, skeleton(), record, false);
        assertEquals(List.of(DepthSelection.Processor.CPU), loader.loads);
    }

    @Test public void noProcessorThatPassesMeansNoDepth() {
        Loader loader = new Loader();
        loader.gpu = new Fake(garbage(), null);
        loader.cpu = new Fake(garbage(), null);
        DepthSelection.Record record = new DepthSelection.Record();
        assertThrows(DepthSelection.SelfTestFailed.class,
            () -> DepthSelection.open(loader, skeleton(), record, true));
        assertEquals(1, loader.cpu.closed);
        assertFalse(record.cpuPassed);
    }

    @Test public void recordsRoundTrip() {
        DepthSelection.Record record = new DepthSelection.Record();
        record.gpuWrong = true;
        record.cpuPassed = true;
        DepthSelection.Record back = DepthSelection.Record.decode(record.encode());
        assertTrue(back.gpuWrong && back.cpuPassed);
        assertFalse(back.gpuPassed);
    }
}
