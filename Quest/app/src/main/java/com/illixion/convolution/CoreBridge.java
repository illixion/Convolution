package com.illixion.convolution;

import com.illixion.convolution.data.CoreException;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;

/** The JNI door to the Swift core: one UTF-8 JSON command in, one reply out. */
public final class CoreBridge {
    static { System.loadLibrary("quest_player"); }
    private static native byte[] callBytes(byte[] input);

    /** The raw reply, or null when the core gave none. */
    public static String callText(String request) {
        byte[] result = callBytes(request.getBytes(StandardCharsets.UTF_8));
        return result == null ? null : new String(result, StandardCharsets.UTF_8);
    }

    static JSONObject call(JSONObject request) throws Exception {
        if (!request.has("protocolVersion")) request.put("protocolVersion", 1);
        String result = callText(request.toString());
        if (result == null) throw new CoreException("unavailable", "Swift core unavailable");
        JSONObject reply = new JSONObject(result);
        if (reply.optInt("protocolVersion", 0) != 1) throw new CoreException("protocol", "Unsupported Swift core protocol version");
        if (reply.has("error")) throw new CoreException(reply.optString("errorCode", "request_failed"), reply.getString("error"));
        return reply;
    }
}
