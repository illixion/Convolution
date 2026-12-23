package com.illixion.convolution.spike

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder

/** The fixture measure.py leaves in files/: the disposable dev server's sign-in and the demo's name. */
data class SpikeServer(val base: String, val username: String, val password: String, val title: String)

/** The first [CLIP_SECONDS] of the demo, fetched from the plugin and handed to the native engine. */
class SpikeClip(val engineClip: Long, val video: File, val token: String, val elements: Int, val segments: Int) {
    companion object {
        const val CLIP_SECONDS = 60L
        private const val CLIENT = "MediaBrowser Client=\"objaudio-spike\", Device=\"quest\", DeviceId=\"objaudio-spike\", Version=\"1\""

        private fun open(server: SpikeServer, path: String, token: String?): HttpURLConnection =
            (URL(server.base + path).openConnection() as HttpURLConnection).apply {
                connectTimeout = 15_000
                readTimeout = 90_000
                setRequestProperty("Authorization", if (token == null) CLIENT else "MediaBrowser Token=\"$token\"")
            }

        private fun get(server: SpikeServer, path: String, token: String?): ByteArray {
            val connection = open(server, path, token)
            check(connection.responseCode == 200) { "HTTP ${connection.responseCode} for ${path.substringBefore('?')}" }
            return connection.inputStream.use { it.readBytes() }
        }

        /** Blocking. [codec] is "flac" or "opus"; [cache] keeps the video between runs. */
        fun load(server: SpikeServer, codec: String, cache: File): SpikeClip {
            val signIn = open(server, "/Users/AuthenticateByName", null).apply {
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
            }
            signIn.outputStream.use {
                it.write(JSONObject().put("Username", server.username).put("Pw", server.password).toString().toByteArray())
            }
            check(signIn.responseCode == 200) { "sign-in failed: HTTP ${signIn.responseCode}" }
            val session = JSONObject(signIn.inputStream.use { String(it.readBytes()) })
            val token = session.getString("AccessToken")
            val user = session.getJSONObject("User").getString("Id")
            val search = URLEncoder.encode(server.title, "UTF-8")
            val items = JSONObject(String(get(server, "/Items?Recursive=true&IncludeItemTypes=Movie&userId=$user&searchTerm=$search", token)))
                .getJSONArray("Items")
            val item = (0 until items.length()).map(items::getJSONObject).first { it.getString("Name") == server.title }.getString("Id")

            val scene = JSONObject(String(get(server, "/AtmosObjects/$item/Scene?startSeconds=0", token)))
            val rate = scene.getInt("sampleRate")
            val segmentFrames = scene.getLong("segmentFrames")
            val startFrame = Math.round(scene.getDouble("startSeconds") * rate)
            val loopFrames = CLIP_SECONDS * rate
            val elements = scene.getJSONArray("elements").let { list -> (0 until list.length()).map(list::getJSONObject) }
            val groups = scene.getJSONArray("groups").let { list -> Array(list.length()) { ints(list.getJSONArray(it)) } }
            val needed = ((loopFrames - startFrame + segmentFrames - 1) / segmentFrames).toInt()
            val segments = minOf(needed, scene.getInt("segmentCount"))
            val clip = SpikeNative.createClip(rate, segmentFrames, startFrame, loopFrames,
                IntArray(elements.size) { elements[it].getInt("id") },
                IntArray(elements.size) { elements[it].getInt("channel") },
                BooleanArray(elements.size) { elements[it].getString("kind") == "bed" },
                groups, segments)
            val index = elements.withIndex().associate { it.value.getInt("id") to it.index }
            for (n in 0 until segments) {
                val base = "/AtmosObjects/$item/Segments/$n"
                // A segment the server has not decoded yet waits there for up to 45 s.
                if (codec == "opus") {
                    SpikeNative.setSegmentAudio(clip, n, null, get(server, "$base/Bundle?codec=opus&bitrate=128000", token))
                } else {
                    SpikeNative.setSegmentAudio(clip, n, Array(groups.size) { get(server, "$base/$it", token) }, null)
                }
                val events = JSONArray(String(get(server, "$base/Events", token)))
                val byElement = (0 until events.length()).map(events::getJSONObject).groupBy { index[it.getInt("id")] }
                for ((element, list) in byElement) {
                    if (element == null) continue
                    val pos = FloatArray(list.size * 3) { Float.NaN }
                    list.forEachIndexed { i, event ->
                        event.optJSONArray("pos")?.let { p -> for (k in 0 until 3) pos[3 * i + k] = p.getDouble(k).toFloat() }
                    }
                    SpikeNative.setSegmentTrack(clip, n, element,
                        LongArray(list.size) { list[it].getLong("t") },
                        LongArray(list.size) { list[it].getLong("ramp") },
                        FloatArray(list.size) { list[it].getDouble("gain").toFloat() }, pos)
                }
            }
            return SpikeClip(clip, video(server, item, token, cache), token, elements.size, segments)
        }

        /** The demo file itself, so the headset can be unplugged for the run. */
        private fun video(server: SpikeServer, item: String, token: String, cache: File): File {
            val file = File(cache, "objaudio-demo.mkv")
            val connection = open(server, "/Videos/$item/stream?static=true", token)
            check(connection.responseCode == 200) { "video: HTTP ${connection.responseCode}" }
            val length = connection.contentLengthLong
            if (file.length() == length) { connection.disconnect(); return file }
            val part = File(cache, "objaudio-demo.part")
            connection.inputStream.use { input -> part.outputStream().use { input.copyTo(it, 1 shl 20) } }
            check(part.length() == length || length < 0) { "video download was cut short" }
            check(part.renameTo(file)) { "video could not be kept" }
            return file
        }

        private fun ints(array: JSONArray) = IntArray(array.length()) { array.getInt(it) }
    }
}
