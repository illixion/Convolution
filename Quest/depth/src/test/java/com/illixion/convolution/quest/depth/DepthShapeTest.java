package com.illixion.convolution.quest.depth;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;

import org.junit.Test;

public class DepthShapeTest {
    @Test public void picksTheSizeNearestThePicturesShape() {
        assertEquals(DepthShape.WIDE, DepthShape.forPicture(1920, 1080));
        assertEquals(DepthShape.WIDE, DepthShape.forPicture(3000, 1000));
        assertEquals(DepthShape.STANDARD, DepthShape.forPicture(3000, 2000));   // 3:2
        assertEquals(DepthShape.STANDARD, DepthShape.forPicture(4032, 3024));
        assertEquals(DepthShape.STANDARD, DepthShape.forPicture(1000, 1000));
        assertEquals(DepthShape.TALL, DepthShape.forPicture(999, 1000));
        assertEquals(DepthShape.TALL, DepthShape.forPicture(1080, 1920));
    }

    @Test public void letterboxesKeepingProportionsAndCentred() {
        DepthShape.Content wide = DepthShape.STANDARD.content(1920, 1080);
        assertEquals(686, wide.width);
        assertEquals(386, wide.height);
        assertEquals(0, wide.left);
        assertEquals(66, wide.top);
        DepthShape.Content tall = DepthShape.STANDARD.content(1000, 2000);
        assertEquals(259, tall.width);
        assertEquals(518, tall.height);
        assertEquals((686 - 259) / 2, tall.left);
        DepthShape.Content tiny = DepthShape.STANDARD.content(10000, 1);
        assertEquals(1, tiny.height);
    }

    @Test public void padsWithTheModelsMeanAndKeepsThePicturesPixels() {
        DepthShape shape = DepthShape.STANDARD;
        DepthShape.Content content = shape.content(2, 1);   // fills the width, letterboxed above and below
        int[] pixels = new int[content.width * content.height];
        java.util.Arrays.fill(pixels, 0xff3366ff);
        float[] input = shape.input(content, pixels);
        assertEquals(shape.width * shape.height * 3, input.length);
        assertEquals(0.485f, input[0], 1e-6);   // above the picture
        assertEquals(0.456f, input[1], 1e-6);
        assertEquals(0.406f, input[2], 1e-6);
        int first = (content.top * shape.width + content.left) * 3;
        assertEquals(0x33 / 255f, input[first], 1e-6);
        assertEquals(0x66 / 255f, input[first + 1], 1e-6);
        assertEquals(1f, input[first + 2], 1e-6);
        assertThrows(IllegalArgumentException.class, () -> shape.input(content, new int[3]));
    }

    @Test public void cropsTheDepthAndScalesItFromFarToNear() {
        DepthShape shape = DepthShape.STANDARD;
        DepthShape.Content content = shape.content(686, 259);
        float[] output = new float[shape.width * shape.height];
        java.util.Arrays.fill(output, 1000f);   // the padding's depth must not count
        for (int y = 0; y < content.height; y++) {
            for (int x = 0; x < content.width; x++) {
                output[(content.top + y) * shape.width + content.left + x] = x < content.width / 2 ? 2f : 6f;
            }
        }
        byte[] map = shape.depth(content, output);
        assertEquals(content.width * content.height, map.length);
        assertEquals(0, map[0] & 255);
        assertEquals(255, map[content.width - 1] & 255);
    }

    @Test public void refusesAnOutputWithoutDepth() {
        DepthShape shape = DepthShape.WIDE;
        DepthShape.Content content = shape.content(518, 294);
        float[] flat = new float[shape.width * shape.height];
        assertThrows(IllegalStateException.class, () -> shape.depth(content, flat));
        flat[7] = Float.NaN;
        assertThrows(IllegalStateException.class, () -> shape.depth(content, flat));
        assertThrows(IllegalStateException.class, () -> shape.depth(content, new float[3]));
    }

    @Test public void everySizeHasASkeletonInTheAssets() {
        for (DepthShape shape : DepthShape.values()) {
            assertArrayEquals(new boolean[] {true},
                new boolean[] {new java.io.File("src/main/assets/" + shape.skeleton()).isFile()});
        }
    }
}
