package com.illixion.convolution.quest.depth;

import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.concurrent.CancellationException;
import java.util.function.BooleanSupplier;

/**
 * The official Depth Anything V2 Small weights (Apache-2.0), pinned by revision, size and
 * SHA-256. We host no model files. Plain Java, so it is tested on the Mac.
 */
public final class DepthDownload {
    public static final String REVISION = "5426e4f0f36572d16453bbda7a8389317b1bef99";
    public static final String URL_PINNED = "https://huggingface.co/depth-anything/Depth-Anything-V2-Small-hf/resolve/"
        + REVISION + "/model.safetensors";
    public static final long SIZE = 99_173_660L;
    public static final String SHA256 = "3152477ce0d8d6978d76b995120de97cb5b928701fd0f817769f59e249a16b70";

    private DepthDownload() {}

    public interface Progress { void fraction(float fraction); }

    /**
     * Downloads to `destination`, which appears only when the whole file matches the size and
     * checksum. Redirects (Hugging Face sends one to its file host) are followed.
     */
    public static void fetch(String url, long size, String sha256, File destination, Progress progress,
                             BooleanSupplier cancelled) throws IOException {
        File part = new File(destination.getPath() + ".part");
        HttpURLConnection connection = (HttpURLConnection) new URL(url).openConnection();
        connection.setConnectTimeout(15_000);
        connection.setReadTimeout(30_000);
        boolean done = false;
        try {
            int code = connection.getResponseCode();
            if (code != HttpURLConnection.HTTP_OK) throw new IOException("the model server answered " + code);
            MessageDigest digest = digest();
            try (InputStream in = connection.getInputStream(); OutputStream out = new FileOutputStream(part)) {
                byte[] buffer = new byte[256 * 1024];
                long total = 0;
                int reported = -1;
                for (int n = in.read(buffer); n >= 0; n = in.read(buffer)) {
                    if (cancelled.getAsBoolean()) throw new CancellationException("download cancelled");
                    total += n;
                    if (total > size) throw new IOException("the model file is larger than expected");
                    digest.update(buffer, 0, n);
                    out.write(buffer, 0, n);
                    int permille = (int) (total * 1000 / size);
                    if (permille != reported) {
                        reported = permille;
                        progress.fraction(permille / 1000f);
                    }
                }
                if (total != size) throw new IOException("the download ended early (" + total + " of " + size + " bytes)");
            }
            if (!hex(digest.digest()).equals(sha256)) throw new IOException("the downloaded model does not match its checksum");
            Files.move(part.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            done = true;
        } finally {
            connection.disconnect();
            if (!done) Files.deleteIfExists(part.toPath());
        }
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
}
