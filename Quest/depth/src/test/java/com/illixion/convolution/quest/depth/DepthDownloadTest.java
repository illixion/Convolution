package com.illixion.convolution.quest.depth;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CancellationException;
import org.junit.After;
import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

public class DepthDownloadTest {
    @Rule public final TemporaryFolder folder = new TemporaryFolder();
    private final byte[] file = new byte[600_000];
    private ServerSocket server;

    @Before public void serve() throws IOException {
        for (int i = 0; i < file.length; i++) file[i] = (byte) (i * 31);
        server = new ServerSocket(0, 10, InetAddress.getLoopbackAddress());
        new Thread(() -> {
            while (!server.isClosed()) {
                try (Socket socket = server.accept()) {
                    BufferedReader in = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
                    String request = in.readLine();
                    for (String line = in.readLine(); line != null && !line.isEmpty(); line = in.readLine()) { }
                    if (request != null) answer(request.split(" ")[1], socket.getOutputStream());
                } catch (IOException closed) {
                    // the client went away, or the test ended
                }
            }
        }).start();
    }

    private void answer(String path, OutputStream out) throws IOException {
        String status = "200 OK", headers = "Content-Length: " + file.length;
        byte[] body = file;
        if (path.equals("/redirect")) {
            status = "302 Found";
            headers = "Location: " + url("/model") + "\r\nContent-Length: 0";
            body = new byte[0];
        } else if (path.equals("/short")) {
            headers = "Content-Length: 1000";
            body = java.util.Arrays.copyOf(file, 1000);
        } else if (path.equals("/missing")) {
            status = "404 Not Found";
            headers = "Content-Length: 0";
            body = new byte[0];
        }
        out.write(("HTTP/1.1 " + status + "\r\n" + headers + "\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
        out.write(body);
        out.flush();
    }

    @After public void stop() throws IOException { server.close(); }

    private String url(String path) { return "http://127.0.0.1:" + server.getLocalPort() + path; }

    private String sha() throws Exception {
        StringBuilder text = new StringBuilder();
        for (byte b : MessageDigest.getInstance("SHA-256").digest(file)) text.append(String.format("%02x", b & 255));
        return text.toString();
    }

    private void fetch(String path, long size, String sha, File out, List<Float> progress) throws IOException {
        DepthDownload.fetch(url(path), size, sha, out, progress::add, () -> false);
    }

    @Test public void keepsAFileThatMatchesAndReportsProgress() throws Exception {
        File out = new File(folder.getRoot(), "model");
        List<Float> progress = new ArrayList<>();
        fetch("/redirect", file.length, sha(), out, progress);
        assertArrayEquals(file, Files.readAllBytes(out.toPath()));
        assertEquals(1f, progress.get(progress.size() - 1), 0);
        assertTrue(progress.size() > 1);
        for (int i = 1; i < progress.size(); i++) assertTrue(progress.get(i) > progress.get(i - 1));
    }

    @Test public void keepsNothingThatDoesNotMatch() throws Exception {
        File out = new File(folder.getRoot(), "model");
        File part = new File(out.getPath() + ".part");
        String sha = sha();
        for (String path : new String[] {"/short", "/missing"}) {
            assertThrows(IOException.class, () -> fetch(path, file.length, sha, out, new ArrayList<>()));
        }
        assertThrows(IOException.class, () -> fetch("/model", file.length - 1, sha, out, new ArrayList<>()));
        assertThrows(IOException.class, () -> fetch("/model", file.length + 1, sha, out, new ArrayList<>()));
        assertThrows(IOException.class, () -> fetch("/model", file.length, "0".repeat(64), out, new ArrayList<>()));
        assertFalse(out.exists());
        assertFalse(part.exists());
    }

    @Test public void stopsWhenCancelled() throws Exception {
        File out = new File(folder.getRoot(), "model");
        String sha = sha();
        assertThrows(CancellationException.class,
            () -> DepthDownload.fetch(url("/model"), file.length, sha, out, value -> {}, () -> true));
        assertFalse(out.exists());
        assertFalse(new File(out.getPath() + ".part").exists());
    }

    @Test public void thePinNamesTheOfficialRevision() {
        assertTrue(DepthDownload.URL_PINNED.startsWith("https://huggingface.co/depth-anything/"));
        assertTrue(DepthDownload.URL_PINNED.contains(DepthDownload.REVISION));
        assertEquals(64, DepthDownload.SHA256.length());
    }
}
