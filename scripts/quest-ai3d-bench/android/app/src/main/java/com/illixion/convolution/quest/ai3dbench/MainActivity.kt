package com.illixion.convolution.quest.ai3dbench

import android.app.Activity
import android.os.Bundle
import android.os.PowerManager
import android.util.Log
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import android.widget.TextView
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * One run per launch, driven by intent extras (see run.sh and Config). Result rows are JSON lines in
 * files/results/<run>.jsonl and in logcat under AI3DBench; the last is {"done":...}.
 */
class MainActivity : Activity(), SurfaceHolder.Callback {
    private val created = CountDownLatch(1)
    @Volatile private var surface: Surface? = null
    @Volatile private var gone = false
    private var wanted = 0 to 0

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val extras = intent.extras
        val run = extras?.getString("run")
        if (extras == null || run == null) {
            setContentView(TextView(this).apply { text = "AI 3D video bench: run.sh drives this." })
            return
        }
        val cfg = Config.from(extras)
        if (cfg.phase == "chain" && !cfg.offscreen) {
            val (eyeWidth, eyeHeight) = cfg.eyeSize
            wanted = eyeWidth * 2 to eyeHeight
            val view = SurfaceView(this)
            view.holder.setFixedSize(eyeWidth * 2, eyeHeight)
            view.holder.addCallback(this)
            setContentView(view)
        } else {
            setContentView(TextView(this).apply { text = "${cfg.phase} ${cfg.res}" })
        }
        val out = File(File(filesDir, "results").apply { mkdirs() }, "$run.jsonl")
        val report: (JSONObject) -> Unit = { row ->
            row.put("run", run)
            val line = row.toString()
            out.appendText(line + "\n")
            Log.i(TAG, line)
        }
        Thread({
            val wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ai3dbench:run").apply { acquire(2 * 3600_000L) }
            try {
                report(Device.thermal(this, Device.info(this)))
                val data = File(filesDir, "data")
                val clips = File(filesDir, "clips")
                when (cfg.phase) {
                    "chain" -> {
                        if (!cfg.offscreen) created.await(8, TimeUnit.SECONDS)
                        Chain(this, cfg, surface, { gone }, report).run(data, clips)
                    }
                    "decode" -> Phases.decode(this, cfg, clips, report)
                    "infer" -> Phases.infer(this, data, cfg.depth.split(','), cfg.priority, report)
                    else -> report(JSONObject().put("kind", "error").put("error", "unknown phase ${cfg.phase}"))
                }
            } catch (error: Throwable) {
                report(JSONObject().put("kind", "error").put("error", error.javaClass.simpleName + ": " + error.message?.take(300))
                    .put("stack", error.stackTraceToString().take(1500)))
            } finally {
                report(JSONObject().put("done", cfg.phase))
                wake.release()
            }
        }, "bench").start()
    }

    override fun surfaceCreated(holder: SurfaceHolder) {}

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        surface = holder.surface
        gone = false
        if (width == wanted.first && height == wanted.second) created.countDown()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        gone = true
    }

    companion object { const val TAG = "AI3DBench" }
}
