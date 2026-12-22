package com.illixion.convolution.quest.depthprobe

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import org.json.JSONObject

object Device {
    fun info(context: Context) = JSONObject()
        .put("kind", "device").put("model", Build.MODEL).put("soc", Build.SOC_MODEL)
        .put("sdk", Build.VERSION.SDK_INT).put("build", Build.VERSION.INCREMENTAL)

    fun thermal(context: Context, row: JSONObject): JSONObject {
        val power = context.getSystemService(PowerManager::class.java)
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val headroom = power.getThermalHeadroom(0)
        return row.put("thermal_status", power.currentThermalStatus)
            .put("headroom", if (headroom.isNaN()) "nan" else headroom.toDouble())
            .put("battery_c", (battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0) / 10.0)
            .put("interactive", power.isInteractive)
    }

    /** Can an app reach the Hexagon DSP at all? QNN HTP needs these device nodes and libcdsprpc. */
    fun npu(report: (JSONObject) -> Unit) {
        for (path in listOf("/dev/adsprpc-smd", "/dev/adsprpc-smd-secure", "/dev/fastrpc-cdsp", "/dev/dma_heap/system")) {
            val row = JSONObject().put("kind", "open").put("path", path)
            try {
                Os.close(Os.open(path, OsConstants.O_RDONLY, 0))
                row.put("ok", true)
            } catch (error: ErrnoException) {
                row.put("ok", false).put("errno", OsConstants.errnoName(error.errno))
            }
            report(row)
        }
        for (library in listOf("cdsprpc", "OpenCL")) {
            val row = JSONObject().put("kind", "dlopen").put("lib", library)
            try {
                System.loadLibrary(library)
                row.put("ok", true)
            } catch (error: Throwable) {
                row.put("ok", false).put("error", error.message?.take(200))
            }
            report(row)
        }
    }
}
