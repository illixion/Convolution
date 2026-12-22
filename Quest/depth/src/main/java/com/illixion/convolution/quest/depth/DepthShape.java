package com.illixion.convolution.quest.depth;

/**
 * The model input sizes photos use, and the letterbox into them. A picture takes the size whose
 * shape is nearest its own, keeps its proportions inside it and has the rest filled with the
 * ImageNet mean (zero to the model). Its depth comes back without that fill, so the map has the
 * picture's shape.
 */
public enum DepthShape {
    WIDE(518, 294), STANDARD(686, 518), TALL(518, 686);

    public final int width, height;

    DepthShape(int width, int height) {
        this.width = width;
        this.height = height;
    }

    /** The skeleton in the assets that builds this size. */
    public String skeleton() { return "depth-skeletons/dav2s_" + width + "x" + height + ".skel"; }

    /** Where the picture sits inside the input. */
    public static final class Content {
        public final int left, top, width, height;

        Content(int left, int top, int width, int height) {
            this.left = left;
            this.top = top;
            this.width = width;
            this.height = height;
        }
    }

    /** The size whose aspect ratio is nearest the picture's, compared as ratios (so 2:1 and 1:2 are as far apart from square). */
    public static DepthShape forPicture(int width, int height) {
        double aspect = Math.log((double) width / height);
        DepthShape best = STANDARD;
        double distance = Double.MAX_VALUE;
        // Landscape first, so a square picture (equally far from 686x518 and 518x686) takes the landscape one.
        for (DepthShape shape : new DepthShape[] {STANDARD, WIDE, TALL}) {
            double d = Math.abs(aspect - Math.log((double) shape.width / shape.height));
            if (d < distance - 1e-9) {
                best = shape;
                distance = d;
            }
        }
        return best;
    }

    /** The picture scaled to fit, centred. */
    public Content content(int pictureWidth, int pictureHeight) {
        double scale = Math.min((double) width / pictureWidth, (double) height / pictureHeight);
        int w = Math.min(Math.max((int) Math.round(pictureWidth * scale), 1), width);
        int h = Math.min(Math.max((int) Math.round(pictureHeight * scale), 1), height);
        return new Content((width - w) / 2, (height - h) / 2, w, h);
    }

    private static final float[] MEAN = {0.485f, 0.456f, 0.406f};

    /** The model's input, NHWC RGB 0..1, from the content's ARGB pixels (content.width x content.height). */
    public float[] input(Content content, int[] pixels) {
        if (pixels.length != content.width * content.height) throw new IllegalArgumentException("wrong picture size");
        float[] input = new float[width * height * 3];
        for (int i = 0; i < input.length; i += 3) {
            input[i] = MEAN[0];
            input[i + 1] = MEAN[1];
            input[i + 2] = MEAN[2];
        }
        for (int y = 0; y < content.height; y++) {
            int out = ((content.top + y) * width + content.left) * 3;
            int in = y * content.width;
            for (int x = 0; x < content.width; x++, out += 3) {
                int pixel = pixels[in + x];
                input[out] = ((pixel >> 16) & 255) / 255f;
                input[out + 1] = ((pixel >> 8) & 255) / 255f;
                input[out + 2] = (pixel & 255) / 255f;
            }
        }
        return input;
    }

    /**
     * The content's part of the model's output (inverse depth, larger is nearer), scaled so the
     * farthest is 0 and the nearest 255. Throws if the model gave no depth, rather than showing
     * something flat as 3D.
     */
    public byte[] depth(Content content, float[] output) {
        if (output.length != width * height) throw new IllegalStateException("the model's output has the wrong size");
        float low = Float.POSITIVE_INFINITY, high = Float.NEGATIVE_INFINITY;
        for (int y = 0; y < content.height; y++) {
            int at = (content.top + y) * width + content.left;
            for (int x = 0; x < content.width; x++) {
                float value = output[at + x];
                if (!Float.isFinite(value)) throw new IllegalStateException("non-finite depth");
                low = Math.min(low, value);
                high = Math.max(high, value);
            }
        }
        if (!(high > low)) throw new IllegalStateException("no depth variation");
        byte[] map = new byte[content.width * content.height];
        float scale = 255f / (high - low);
        for (int y = 0; y < content.height; y++) {
            int at = (content.top + y) * width + content.left;
            for (int x = 0; x < content.width; x++) {
                map[y * content.width + x] = (byte) Math.round((output[at + x] - low) * scale);
            }
        }
        return map;
    }
}
