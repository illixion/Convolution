package com.illixion.convolution.spike

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.PowerManager
import android.util.Log
import org.json.JSONObject
import java.io.File

/** One run's figures, a JSON object a line, in files/objaudio/<run>.jsonl and logcat. */
class SpikeReport(private val context: Context, run: String) {
    private val file = File(context.filesDir, "objaudio/$run.jsonl").apply { parentFile?.mkdirs(); writeText("") }
    private val power = context.getSystemService(PowerManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)

    @Synchronized fun line(type: String, fields: JSONObject = JSONObject()) {
        val text = fields.put("type", type).put("uptimeMs", android.os.SystemClock.elapsedRealtime()).toString()
        file.appendText(text + "\n")
        Log.i("ConvolutionObjAudio", text)
    }

    /** Thermal and battery figures, added to [fields]. */
    fun device(fields: JSONObject): JSONObject {
        val state = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val headroom = power.getThermalHeadroom(0)
        return fields
            .put("thermalStatus", power.currentThermalStatus)
            .put("thermalHeadroom", if (headroom.isNaN()) JSONObject.NULL else headroom.toDouble())
            .put("batteryPercent", battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY))
            .put("batteryCurrentUa", battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW))
            .put("batteryTempC", (state?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0) / 10.0)
            .put("plugged", (state?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0)
    }
}

/** Audio/video offsets in milliseconds: positive when the picture is ahead of the sound. */
class OffsetStats {
    private val bins = IntArray(2001)  // 1 ms each, -1000…1000
    private var count = 0L
    private var sum = 0.0

    @Synchronized fun add(ms: Double) {
        bins[(ms.coerceIn(-1000.0, 1000.0) + 1000).toInt()]++
        count++
        sum += ms
    }

    @Synchronized fun json(): JSONObject {
        fun percentile(p: Double): Int {
            var seen = 0L
            for (i in bins.indices) { seen += bins[i]; if (seen >= count * p) return i - 1000 }
            return 0
        }
        val out = JSONObject().put("frames", count)
        if (count > 0) out.put("meanMs", sum / count).put("p1Ms", percentile(0.01)).put("p99Ms", percentile(0.99))
            .put("minMs", bins.indexOfFirst { it > 0 } - 1000).put("maxMs", bins.indexOfLast { it > 0 } - 1000)
        return out
    }
}
