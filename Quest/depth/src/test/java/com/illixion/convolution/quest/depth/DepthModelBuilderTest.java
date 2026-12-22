package com.illixion.convolution.quest.depth;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertThrows;
import static org.junit.Assume.assumeNotNull;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

public class DepthModelBuilderTest {
    @Rule public final TemporaryFolder folder = new TemporaryFolder();

    private static byte[] floats(float... values) {
        ByteBuffer bytes = ByteBuffer.allocate(values.length * 4).order(ByteOrder.LITTLE_ENDIAN);
        bytes.asFloatBuffer().put(values);
        return bytes.array();
    }

    private static String sha(byte[] data) throws Exception {
        StringBuilder text = new StringBuilder();
        for (byte b : MessageDigest.getInstance("SHA-256").digest(data)) text.append(String.format("%02x", b & 255));
        return text.toString();
    }

    private static byte[] concat(byte[]... parts) throws IOException {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (byte[] part : parts) out.write(part);
        return out.toByteArray();
    }

    private DepthModelBuilder.Skeleton skeleton(byte[] weights, byte[] model, byte[] body, String... steps) throws Exception {
        StringBuilder head = new StringBuilder("DEPTHSKEL 1\nname test\ninput 16 16\n")
            .append("weights ").append(sha(weights)).append(' ').append(weights.length).append('\n')
            .append("model ").append(sha(model)).append(' ').append(model.length).append('\n')
            .append("golden 0.5 1.5\n");
        for (String step : steps) head.append(step).append('\n');
        head.append("body ").append(body.length).append('\n');
        return DepthModelBuilder.read(new ByteArrayInputStream(concat(head.toString().getBytes(StandardCharsets.US_ASCII), body)));
    }

    @Test public void refillsASkeletonWithEveryKindOfStep() throws Exception {
        float[] w = new float[24];
        for (int i = 0; i < w.length; i++) w[i] = i + 1;
        byte[] weights = floats(w);
        byte[] copy = floats(w[0], w[1]);
        byte[] scale = floats(w[2] * 0.5f, w[3] * 0.5f);
        byte[] rows = floats(w[4] * w[8], w[5] * w[8], w[6] * w[9], w[7] * w[9]);
        // [O=1, I=2, H=2, W=2] -> [O, H, W, I]
        byte[] conv = floats(w[8], w[12], w[9], w[13], w[10], w[14], w[11], w[15]);
        // [I=2, O=1, H=1, W=2] -> [O, H, W, I]
        byte[] tconv = floats(w[16], w[18], w[17], w[19]);
        // A table of 1 + 2x2 positions resized to its own size is itself.
        byte[] table = floats(w[0], w[1], w[2], w[3], w[4]);
        byte[] head = "head".getBytes(StandardCharsets.US_ASCII), tail = "tail".getBytes(StandardCharsets.US_ASCII);
        byte[] model = concat(head, copy, scale, rows, conv, tconv, table, tail);
        int at = head.length;
        String[] steps = new String[6];
        steps[0] = "copy " + at + " " + copy.length + " 0"; at += copy.length;
        steps[1] = "scale " + at + " " + scale.length + " 8 0.5"; at += scale.length;
        steps[2] = "rows " + at + " " + rows.length + " 16 32 2"; at += rows.length;
        steps[3] = "conv " + at + " " + conv.length + " 32 1 2 2 2"; at += conv.length;
        steps[4] = "tconv " + at + " " + tconv.length + " 64 2 1 1 2"; at += tconv.length;
        steps[5] = "positions " + at + " " + table.length + " 0 5 1 2 2";
        DepthModelBuilder.Skeleton s = skeleton(weights, model, concat(head, tail), steps);
        File in = folder.newFile("weights");
        Files.write(in.toPath(), weights);
        File out = new File(folder.getRoot(), "model");
        DepthModelBuilder.build(s, in, out);
        assertArrayEquals(model, Files.readAllBytes(out.toPath()));
        assertEquals(model.length, s.modelSize());
    }

    @Test public void refusesDamagedWeightsAndWritesNothing() throws Exception {
        byte[] weights = floats(1, 2);
        byte[] model = floats(1, 2);
        DepthModelBuilder.Skeleton s = skeleton(weights, model, new byte[0], "copy 0 8 0");
        File in = folder.newFile("weights");
        byte[] damaged = weights.clone();
        damaged[3] ^= 1;
        Files.write(in.toPath(), damaged);
        File out = new File(folder.getRoot(), "model");
        assertThrows(DepthModelBuilder.WrongWeights.class, () -> DepthModelBuilder.build(s, in, out));
        Files.write(in.toPath(), floats(1));
        assertThrows(DepthModelBuilder.WrongWeights.class, () -> DepthModelBuilder.build(s, in, out));
        assertFalse(out.exists());
    }

    @Test public void aWrongResultIsNotKept() throws Exception {
        byte[] weights = floats(1, 2);
        DepthModelBuilder.Skeleton s = skeleton(weights, floats(9, 9), new byte[0], "copy 0 8 0");
        File in = folder.newFile("weights");
        Files.write(in.toPath(), weights);
        File out = new File(folder.getRoot(), "model");
        assertThrows(IOException.class, () -> DepthModelBuilder.build(s, in, out));
        assertFalse(out.exists());
        assertFalse(new File(out.getPath() + ".part").exists());
    }

    /** With DEPTH_WEIGHTS naming the official model.safetensors, every shipped skeleton builds its exporter's file. */
    @Test public void buildsEveryShippedSizeFromTheOfficialWeights() throws Exception {
        String weights = System.getenv("DEPTH_WEIGHTS");
        assumeNotNull(weights);
        File[] skeletons = new File("src/main/assets/depth-skeletons").listFiles();
        assertEquals(4, skeletons.length);
        for (File file : skeletons) {
            DepthModelBuilder.Skeleton s;
            try (InputStream in = new FileInputStream(file)) { s = DepthModelBuilder.read(in); }
            File out = folder.newFile(file.getName() + ".tflite");
            DepthModelBuilder.build(s, new File(weights), out);   // the checksum is the check
            assertEquals(s.modelSize(), out.length());
            assertEquals(256, s.golden.length);
        }
    }
}
