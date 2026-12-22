package com.illixion.convolution.quest.depthprobe

import android.app.Activity
import android.os.Bundle
import android.os.PowerManager
import android.util.Log
import android.view.WindowManager
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONObject
import java.io.File

/**
 * One run per launch, driven by intent extras (see run.sh):
 *   plan=bench|sustain|npu|convert, models=a,b, accel=gpu,cpu, runs=20, minutes=5,
 *   fps=0 (0 = as fast as possible), load=true|false, priority=default|low|high,
 *   precision=default|fp16|fp32, run=<id>
 * Results are JSON lines in files/results.jsonl and in logcat under AI3DProbe.
 */
class MainActivity : Activity() {
    private lateinit var view: TextView
    private val text = StringBuilder()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        view = TextView(this).apply { setPadding(32, 32, 32, 32); textSize = 13f }
        setContentView(ScrollView(this).apply { addView(view) })
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val extras = intent.extras ?: Bundle()
        val plan = extras.getString("plan") ?: return show("idle: launch with --es plan bench|sustain|npu|convert (see run.sh)")
        val runId = extras.getString("run") ?: "manual"
        val out = File(filesDir, "results.jsonl")
        val report: (JSONObject) -> Unit = { row ->
            row.put("run", runId)
            val line = row.toString()
            out.appendText(line + "\n")
            Log.i(TAG, line)
            runOnUiThread { show(line) }
        }
        Thread({
            val wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ai3dprobe:run").apply { acquire(60 * 60_000L) }
            try {
                report(Device.info(this))
                when (plan) {
                    "bench" -> Bench(this, extras, report).bench()
                    "sustain" -> Bench(this, extras, report).sustain()
                    "npu" -> Device.npu(report)
                    "convert" -> ConvertCheck(this, report).run()
                    else -> report(JSONObject().put("error", "unknown plan " + plan))
                }
            } catch (error: Throwable) {
                report(JSONObject().put("error", error.javaClass.simpleName + ": " + error.message?.take(300)))
            } finally {
                wake.release()
                report(JSONObject().put("done", plan))
            }
        }, "probe").start()
    }

    private fun show(line: String) {
        text.append(line).append('\n')
        view.text = text
    }

    companion object { const val TAG = "AI3DProbe" }
}
