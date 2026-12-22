package com.illixion.convolution.quest.depth;

/**
 * Which processor runs the depth model: the GPU when its self-test passes, else the CPU when its
 * does, else none. The self-test is what a checksum cannot see: a GPU that computes the right
 * model wrongly returns a garbage depth map with no error. Each processor is tested once for a
 * model, app version and OS build (the caller keeps the record).
 */
public final class DepthSelection {
    /** Correlation with PyTorch's depth of the test picture that passes (good GPUs score 0.9998 and up). */
    public static final double PASS = 0.999;

    private DepthSelection() {}

    public enum Processor { GPU, CPU }

    /** A loaded model. */
    public interface Runner extends AutoCloseable {
        float[] run(float[] input) throws Exception;
        @Override void close();
    }

    public interface Loader {
        Runner load(Processor processor) throws Exception;
    }

    /** What earlier self-tests of this model found, on this app version and OS build. */
    public static final class Record {
        public boolean gpuPassed, gpuWrong, cpuPassed;

        public String encode() {
            return (gpuPassed ? "g" : "") + (gpuWrong ? "w" : "") + (cpuPassed ? "c" : "");
        }

        public static Record decode(String text) {
            Record record = new Record();
            record.gpuPassed = text.indexOf('g') >= 0;
            record.gpuWrong = text.indexOf('w') >= 0;
            record.cpuPassed = text.indexOf('c') >= 0;
            return record;
        }
    }

    public static final class Choice {
        public final Runner runner;
        public final Processor processor;
        /** The self-test's score, NaN when it passed earlier and was not run now. */
        public final double score;
        /** Why the GPU is not used, or null. */
        public final String gpuProblem;

        Choice(Runner runner, Processor processor, double score, String gpuProblem) {
            this.runner = runner;
            this.processor = processor;
            this.score = score;
            this.gpuProblem = gpuProblem;
        }
    }

    public static final class SelfTestFailed extends Exception {
        SelfTestFailed(String message) { super(message); }
    }

    /**
     * Loads the model on the first processor that works, updating `record`. A GPU that fails to
     * load or run is not remembered (it is tried again next time); one that computes wrongly is.
     */
    public static Choice open(Loader loader, DepthModelBuilder.Skeleton skeleton, Record record, boolean allowGpu)
            throws Exception {
        String problem = allowGpu ? (record.gpuWrong ? "it computes this model wrongly" : null) : "it failed earlier";
        if (allowGpu && !record.gpuWrong) {
            Runner gpu = null;
            try {
                gpu = loader.load(Processor.GPU);
                if (record.gpuPassed) return new Choice(gpu, Processor.GPU, Double.NaN, null);
                double score = score(gpu, skeleton);
                if (score >= PASS) {
                    record.gpuPassed = true;
                    return new Choice(gpu, Processor.GPU, score, null);
                }
                record.gpuWrong = true;
                problem = "self-test score " + score;
                gpu.close();
            } catch (Exception error) {
                if (gpu != null) gpu.close();
                problem = String.valueOf(error.getMessage());
            }
        }
        Runner cpu = loader.load(Processor.CPU);
        double score = Double.NaN;
        if (!record.cpuPassed) {
            try {
                score = score(cpu, skeleton);
            } catch (Exception error) {
                cpu.close();
                throw error;
            }
            if (!(score >= PASS)) {
                cpu.close();
                throw new SelfTestFailed("the CPU's self-test score is " + score);
            }
            record.cpuPassed = true;
        }
        return new Choice(cpu, Processor.CPU, score, problem);
    }

    private static double score(Runner runner, DepthModelBuilder.Skeleton skeleton) throws Exception {
        float[] depth = runner.run(DepthModelBuilder.testInput(skeleton));
        if (depth.length != skeleton.width * skeleton.height) return 0;
        for (float value : depth) if (!Float.isFinite(value)) return 0;
        return DepthModelBuilder.selfTestScore(skeleton, depth);
    }
}
