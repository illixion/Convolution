package com.illixion.convolution.quest.depth;

import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.RandomAccessFile;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.DigestOutputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.List;

/**
 * Builds a depth model for one input size, once, on the device: the official Depth Anything V2
 * Small model.safetensors (downloaded, never hosted by us) refills a skeleton, which is the
 * .tflite with its weight ranges cut out plus one line per range saying how to make it.
 * The result must match the skeleton's SHA-256, so a wrong download or a wrong conversion
 * fails here and cannot turn into a wrong depth map. Plain Java: it runs on the Mac too.
 */
public final class DepthModelBuilder {
    public static final class Skeleton {
        public String name;
        public int width, height;
        /** The PyTorch depth of {@link #testImage}, averaged into 16 x 16. */
        public double[] golden;
        String weightsSha, modelSha;
        long weightsSize, modelSize;
        final List<String[]> ops = new ArrayList<>();
        byte[] body;

        /** The built file's size and checksum. */
        public long modelSize() { return modelSize; }
        public String modelSha() { return modelSha; }
    }

    /** The weights are not the file the skeleton was made from (damaged, or a different revision). */
    public static final class WrongWeights extends IOException {
        WrongWeights() { super("the weights file is not the one this skeleton was made for"); }
    }

    public static Skeleton read(InputStream stream) throws IOException {
        DataInputStream in = new DataInputStream(stream);
        if (!"DEPTHSKEL 1".equals(line(in))) throw new IOException("not a depth model skeleton");
        Skeleton s = new Skeleton();
        while (true) {
            String[] f = line(in).split(" ");
            switch (f[0]) {
                case "name": s.name = f[1]; break;
                case "input": s.width = Integer.parseInt(f[1]); s.height = Integer.parseInt(f[2]); break;
                case "weights": s.weightsSha = f[1]; s.weightsSize = Long.parseLong(f[2]); break;
                case "model": s.modelSha = f[1]; s.modelSize = Long.parseLong(f[2]); break;
                case "golden":
                    s.golden = new double[f.length - 1];
                    for (int i = 1; i < f.length; i++) s.golden[i - 1] = Double.parseDouble(f[i]);
                    break;
                case "body":
                    s.body = new byte[Integer.parseInt(f[1])];
                    in.readFully(s.body);
                    return s;
                default: s.ops.add(f);
            }
        }
    }

    private static String line(InputStream in) throws IOException {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        for (int b = in.read(); b != '\n'; b = in.read()) {
            if (b < 0 || bytes.size() > 100_000) throw new IOException("truncated skeleton");
            bytes.write(b);
        }
        return new String(bytes.toByteArray(), StandardCharsets.US_ASCII);
    }

    /** Writes the model to [out], or throws and leaves nothing there. */
    public static void build(Skeleton s, File weights, File out) throws IOException {
        if (weights.length() != s.weightsSize || !sha256(weights).equals(s.weightsSha)) {
            throw new WrongWeights();
        }
        File part = new File(out.getPath() + ".part");
        MessageDigest digest = digest();
        long at = 0;
        boolean done = false;
        try (RandomAccessFile source = new RandomAccessFile(weights, "r");
             OutputStream o = new DigestOutputStream(new BufferedOutputStream(new FileOutputStream(part), 1 << 20), digest)) {
            int used = 0;
            for (String[] op : s.ops) {
                long offset = Long.parseLong(op[1]);
                int length = Integer.parseInt(op[2]);
                int gap = Math.toIntExact(offset - at);
                o.write(s.body, used, gap);
                used += gap;
                o.write(make(op, length / 4, source));
                at = offset + length;
            }
            o.write(s.body, used, s.body.length - used);
            at += s.body.length - used;
        } finally {
            done = at == s.modelSize && hex(digest.digest()).equals(s.modelSha);
            if (!done) Files.deleteIfExists(part.toPath());
        }
        if (!done) throw new IOException("the built model does not match its checksum");
        Files.move(part.toPath(), out.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
    }

    private static byte[] make(String[] op, int count, RandomAccessFile source) throws IOException {
        long from = Long.parseLong(op[3]);
        float[] out;
        switch (op[0]) {
            case "copy":
                out = floats(source, from, count);
                break;
            case "scale": {
                float factor = Float.parseFloat(op[4]);
                out = floats(source, from, count);
                for (int i = 0; i < count; i++) out[i] *= factor;
                break;
            }
            case "rows": {
                int row = Integer.parseInt(op[5]);
                float[] scale = floats(source, Long.parseLong(op[4]), count / row);
                out = floats(source, from, count);
                for (int i = 0; i < count; i++) out[i] *= scale[i / row];
                break;
            }
            case "conv":      // torch [O, I, H, W] -> tflite [O, H, W, I]
            case "tconv": {   // torch [I, O, H, W] -> tflite [O, H, W, I]
                boolean transposed = op[0].equals("tconv");
                int first = Integer.parseInt(op[4]), second = Integer.parseInt(op[5]);
                int outputs = transposed ? second : first, inputs = transposed ? first : second;
                int height = Integer.parseInt(op[6]), width = Integer.parseInt(op[7]);
                float[] in = floats(source, from, count);
                out = new float[count];
                int k = 0;
                for (int o = 0; o < outputs; o++) for (int h = 0; h < height; h++) for (int w = 0; w < width; w++)
                    for (int i = 0; i < inputs; i++) {
                        int channel = transposed ? i * outputs + o : o * inputs + i;
                        out[k++] = in[(channel * height + h) * width + w];
                    }
                break;
            }
            case "positions": {
                int entries = Integer.parseInt(op[4]), size = Integer.parseInt(op[5]);
                out = positions(floats(source, from, entries * size), entries, size,
                    Integer.parseInt(op[6]), Integer.parseInt(op[7]));
                break;
            }
            default:
                throw new IOException("unknown step " + op[0]);
        }
        if (out.length != count) throw new IOException("step " + op[0] + " made the wrong size");
        ByteBuffer bytes = ByteBuffer.allocate(count * 4).order(ByteOrder.LITTLE_ENDIAN);
        bytes.asFloatBuffer().put(out);
        return bytes.array();
    }

    private static float[] floats(RandomAccessFile source, long at, int count) throws IOException {
        byte[] bytes = new byte[count * 4];
        source.seek(at);
        source.readFully(bytes);
        float[] out = new float[count];
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(out);
        return out;
    }

    // The same arithmetic, in the same order, as convert/common.py: Java never fuses a multiply-add.

    private static final float CUBIC = -0.75f;

    private static float near(float x) { return ((CUBIC + 2) * x - (CUBIC + 3)) * x * x + 1; }

    private static float far(float x) { return ((CUBIC * x - 5 * CUBIC) * x + 8 * CUBIC) * x - 4 * CUBIC; }

    private static void taps(int side, int count, int[][] indices, float[][] weights) {
        float scale = (float) side / (float) count;
        for (int i = 0; i < count; i++) {
            float at = scale * (i + 0.5f) - 0.5f;
            int base = (int) Math.floor(at);
            float t = at - base;
            float u = 1 - t;
            for (int k = 0; k < 4; k++) indices[i][k] = Math.min(Math.max(base + k - 1, 0), side - 1);
            weights[i] = new float[] {far(t + 1), near(t), near(u), far(u + 1)};
        }
    }

    private static float[] positions(float[] table, int entries, int size, int rows, int cols) {
        int side = (int) Math.round(Math.sqrt(entries - 1));
        int[][] ys = new int[rows][4], xs = new int[cols][4];
        float[][] wy = new float[rows][], wx = new float[cols][];
        taps(side, rows, ys, wy);
        taps(side, cols, xs, wx);
        float[] out = new float[(rows * cols + 1) * size];
        System.arraycopy(table, 0, out, 0, size);
        for (int r = 0; r < rows; r++) for (int c = 0; c < cols; c++) for (int d = 0; d < size; d++) {
            float total = 0;
            for (int j = 0; j < 4; j++) {
                int row = (1 + ys[r][j] * side) * size + d;
                float sum = table[row + xs[c][0] * size] * wx[c][0];
                for (int i = 1; i < 4; i++) sum = sum + table[row + xs[c][i] * size] * wx[c][i];
                total = j == 0 ? sum * wy[r][j] : total + sum * wy[r][j];
            }
            out[(1 + r * cols + c) * size + d] = total;
        }
        return out;
    }

    // Self-test: what the file check cannot see is a GPU that computes the right model wrongly.

    /** convert/common.py's test_image: interleaved RGB bytes. */
    public static byte[] testImage(int width, int height) {
        int horizon = height * 2 / 5;
        byte[] out = new byte[width * height * 3];
        int[][] boxes = {{62, 28, 72, 52, 120, 130, 150}, {18, 30, 38, 68, 170, 70, 60}, {55, 45, 90, 92, 60, 130, 80}};
        for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) {
            int r, g, b;
            if (y < horizon) {
                r = 110 + 90 * y / horizon; g = 150 + 70 * y / horizon; b = 235;
            } else {
                int depth = Math.max(y - horizon + 1, 1);
                int u = Math.floorDiv((x - width / 2) * 256, depth), v = height * 1024 / depth;
                int check = Math.floorMod(Math.floorDiv(u, 96) + v / 160, 2);
                int shade = 128 + 127 * Math.min(depth, height - horizon) / (height - horizon);
                r = (90 + 90 * check) * shade / 255; g = (80 + 85 * check) * shade / 255; b = (70 + 75 * check) * shade / 255;
            }
            for (int[] box : boxes) {
                int left = width * box[0] / 100, top = height * box[1] / 100, right = width * box[2] / 100, bottom = height * box[3] / 100;
                if (x >= left && x < right && y >= top && y < bottom) { r = box[4]; g = box[5]; b = box[6]; }
                if (x >= right && x < right + (right - left) / 5 && y >= top - (x - right) / 2 && y < bottom - (x - right)) {
                    r = box[4] * 3 / 5; g = box[5] * 3 / 5; b = box[6] * 3 / 5;
                }
            }
            int k = (y * width + x) * 3;
            out[k] = (byte) r; out[k + 1] = (byte) g; out[k + 2] = (byte) b;
        }
        return out;
    }

    /** The test picture as the model's input: NHWC floats, 0 to 1. */
    public static float[] testInput(Skeleton s) {
        byte[] image = testImage(s.width, s.height);
        float[] input = new float[image.length];
        for (int i = 0; i < image.length; i++) input[i] = (image[i] & 255) / 255f;
        return input;
    }

    /**
     * Correlation of the model's depth for the test picture with PyTorch's. Accept 0.999 or better
     * (measured: 0.9998 and up on good GPUs, 0.54 where the GPU computes a model wrongly).
     */
    public static double selfTestScore(Skeleton s, float[] depth) {
        int n = 16;
        double[] means = new double[n * n];
        for (int r = 0; r < n; r++) for (int c = 0; c < n; c++) {
            int top = r * s.height / n, bottom = (r + 1) * s.height / n, left = c * s.width / n, right = (c + 1) * s.width / n;
            double sum = 0;
            for (int y = top; y < bottom; y++) for (int x = left; x < right; x++) sum += depth[y * s.width + x];
            means[r * n + c] = sum / ((bottom - top) * (right - left));
        }
        double a = 0, b = 0;
        for (int i = 0; i < n * n; i++) { a += means[i]; b += s.golden[i]; }
        a /= n * n; b /= n * n;
        double cov = 0, va = 0, vb = 0;
        for (int i = 0; i < n * n; i++) {
            cov += (means[i] - a) * (s.golden[i] - b);
            va += (means[i] - a) * (means[i] - a);
            vb += (s.golden[i] - b) * (s.golden[i] - b);
        }
        double score = cov / Math.sqrt(va * vb);
        return Double.isNaN(score) ? 0 : score;
    }

    private static MessageDigest digest() {
        try { return MessageDigest.getInstance("SHA-256"); }
        catch (NoSuchAlgorithmException e) { throw new AssertionError(e); }
    }

    private static String hex(byte[] bytes) {
        StringBuilder text = new StringBuilder();
        for (byte b : bytes) text.append(String.format("%02x", b & 255));
        return text.toString();
    }

    private static String sha256(File file) throws IOException {
        MessageDigest digest = digest();
        try (InputStream in = new FileInputStream(file)) {
            byte[] chunk = new byte[1 << 20];
            for (int n = in.read(chunk); n >= 0; n = in.read(chunk)) digest.update(chunk, 0, n);
        }
        return hex(digest.digest());
    }

    /** Host use: SKELETON WEIGHTS OUT [TEST_IMAGE_OUT] */
    public static void main(String[] args) throws IOException {
        Skeleton s;
        try (InputStream in = new FileInputStream(args[0])) { s = read(in); }
        long started = System.nanoTime();
        build(s, new File(args[1]), new File(args[2]));
        System.out.printf("built %s in %d ms%n", s.name, (System.nanoTime() - started) / 1_000_000);
        if (args.length > 3) Files.write(new File(args[3]).toPath(), testImage(s.width, s.height));
    }
}
