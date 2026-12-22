package com.illixion.convolution.quest.ai3dbench

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import org.json.JSONObject

object Device {
    fun info(context: Context) = JSONObject()
        .put("kind", "device").put("model", Build.MODEL).put("soc", Build.SOC_MODEL)
        .put("sdk", Build.VERSION.SDK_INT).put("build", Build.VERSION.INCREMENTAL)

    /** Thermal state; the headroom forecast may only be read about once a second. */
    fun thermal(context: Context, row: JSONObject): JSONObject {
        val power = context.getSystemService(PowerManager::class.java)
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val headroom = power.getThermalHeadroom(0)
        return row.put("thermal_status", power.currentThermalStatus)
            .put("headroom", if (headroom.isNaN()) JSONObject.NULL else headroom.toDouble())
            .put("battery_c", (battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0) / 10.0)
            .put("battery_pct", battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1)
            .put("interactive", power.isInteractive)
    }
}
