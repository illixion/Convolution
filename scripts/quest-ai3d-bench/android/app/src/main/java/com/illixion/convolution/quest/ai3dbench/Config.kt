package com.illixion.convolution.quest.ai3dbench

import android.os.Bundle

/** One run, from the launch intent's extras (all strings, see run.sh). */
data class Config(
    val phase: String,
    val res: String,
    val fps: Int,
    /** Depth for every frame (1), every other frame (2). */
    val every: Int,
    /** Model input, or "none" for the video chain with a flat map and no inference. */
    val depth: String,
    /** Each eye's output size: "source", or a height cap such as "1080". */
    val eye: String,
    val priority: String,
    /** How long before its display time the decoder hands a frame over, as Media3 does. */
    val leadMs: Double,
    val warmup: Double,
    val seconds: Double,
    val offscreen: Boolean,
    /** Save one model input, depth map and warped frame to files/dump, to check the picture by eye. */
    val dump: Boolean,
) {
    val width: Int get() = SIZES.getValue(res).first
    val height: Int get() = SIZES.getValue(res).second
    val clip: String get() = "${res}_$fps.mp4"

    val depthSize: Pair<Int, Int>?
        get() = if (depth == "none") null else depth.split('x').let { it[0].toInt() to it[1].toInt() }

    val eyeSize: Pair<Int, Int>
        get() {
            val cap = eye.toIntOrNull() ?: return width to height
            return if (height <= cap) width to height else (width * cap / height) to cap
        }

    companion object {
        val SIZES = mapOf("720p" to (1280 to 720), "1080p" to (1920 to 1080), "1440p" to (2560 to 1440), "2160p" to (3840 to 2160))

        fun from(e: Bundle) = Config(
            phase = e.getString("phase") ?: "chain",
            res = e.getString("res") ?: "1080p",
            fps = e.getString("fps")?.toInt() ?: 24,
            every = e.getString("every")?.toInt() ?: 2,
            depth = e.getString("depth") ?: "392x224",
            eye = e.getString("eye") ?: "source",
            priority = e.getString("priority") ?: "low",
            leadMs = e.getString("lead")?.toDouble() ?: 50.0,
            warmup = e.getString("warmup")?.toDouble() ?: 3.0,
            seconds = e.getString("seconds")?.toDouble() ?: 12.0,
            offscreen = e.getString("offscreen") == "true",
            dump = e.getString("dump") == "true",
        )
    }
}
