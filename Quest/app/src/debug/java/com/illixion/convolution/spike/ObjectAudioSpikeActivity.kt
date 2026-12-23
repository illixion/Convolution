package com.illixion.convolution.spike

import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.view.Surface
import android.view.WindowManager
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.C
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.audio.AudioRendererEventListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import com.illixion.convolution.R
import com.meta.spatial.core.*
import com.meta.spatial.runtime.ReferenceSpace
import com.meta.spatial.toolkit.*
import com.meta.spatial.vr.VRFeature
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

private const val SCREEN_WIDTH = 2.4f
private const val SCREEN_HEIGHT = SCREEN_WIDTH * 9 / 16

/**
 * The bounded object-audio spike (docs/plans/quest-av-fidelity.md §4.3): the
 * demo clip looped on a fixed screen, its elements rendered binaurally as
 * ExoPlayer's clock, with a GPU load beside it. No UI; debug builds only.
 *
 * Extras: `run` (report name), `sources` (binaural sources, 0 = the scene's),
 * `codec` (flac|opus), `minutes`, `gpuMs` (0 = no load), `block`,
 * `bufferBlocks`.
 */
class ObjectAudioSpikeActivity : AppSystemActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val loader = Executors.newSingleThreadExecutor()
    private var report: SpikeReport? = null
    private var engine = 0L
    private var player: ExoPlayer? = null
    private var surface: Surface? = null
    private var gpu: GpuLoad? = null
    private val offsets = OffsetStats()
    private var startedAtMs = 0L
    private var durationMs = 0L
    private var startBattery = -1
    private var worstThermal = 0
    private var rebuffers = 0
    private var finished = false
    @Volatile private var placed = false
    private val thermal = PowerManager.OnThermalStatusChangedListener { status ->
        worstThermal = maxOf(worstThermal, status)
        report?.line("thermal", JSONObject().put("status", status))
    }

    override fun registerFeatures(): List<SpatialFeature> = listOf(VRFeature(this))

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val run = intent.getStringExtra("run")?.filter { it.isLetterOrDigit() || it == '-' }?.ifEmpty { null } ?: "run"
        val report = SpikeReport(this, run).also { report = it }
        val fixture = File(filesDir, "objaudio-launch.json")
        if (!SpikeNative.available || !fixture.exists()) {
            fail(if (!fixture.exists()) "no objaudio-launch.json" else "built without fetch-deps.sh")
            return
        }
        val json = JSONObject(fixture.readText()).also { fixture.delete() }
        val server = SpikeServer(json.getString("server"), json.getString("username"), json.getString("password"), json.getString("title"))
        val codec = if (intent.getStringExtra("codec") == "opus") "opus" else "flac"
        val sources = intent.getIntExtra("sources", 0)
        val block = intent.getIntExtra("block", 512)
        val bufferBlocks = intent.getIntExtra("bufferBlocks", 4)
        val gpuMs = intent.getIntExtra("gpuMs", 25)
        durationMs = (intent.getFloatExtra("minutes", 30f) * 60_000).toLong()
        report.line("config", report.device(JSONObject()
            .put("model", Build.MODEL).put("fingerprint", Build.FINGERPRINT)
            .put("codec", codec).put("requestedSources", sources).put("block", block)
            .put("bufferBlocks", bufferBlocks).put("gpuMs", gpuMs).put("minutes", durationMs / 60_000.0)))
        getSystemService(PowerManager::class.java).addThermalStatusListener(mainExecutor, thermal)
        loader.execute {
            try {
                val clip = SpikeClip.load(server, codec, cacheDir)
                val started = SpikeNative.start(clip.engineClip, sources, block, bufferBlocks, true)
                check(started != 0L) { "the audio engine did not start (see logcat)" }
                main.post {
                    if (finished || isDestroyed) { SpikeNative.stop(started); return@post }
                    engine = started
                    report.line("loaded", JSONObject().put("elements", clip.elements).put("segments", clip.segments)
                        .put("videoBytes", clip.video.length()))
                    if (gpuMs > 0) gpu = GpuLoad(gpuMs.toFloat())
                    play(clip.video)
                }
            } catch (problem: Exception) {
                // Never the message: it can carry the server's address.
                main.post { fail("load failed: ${problem.javaClass.simpleName} ${problem.message?.substringBefore("://")?.take(80)}") }
            }
        }
    }

    private fun play(video: File) {
        val clock = ObjectClockRenderer(engine)
        val factory = object : DefaultRenderersFactory(this) {
            override fun buildAudioRenderers(context: android.content.Context, extensionRendererMode: Int,
                                             mediaCodecSelector: MediaCodecSelector, enableDecoderFallback: Boolean,
                                             audioSink: AudioSink, eventHandler: Handler,
                                             eventListener: AudioRendererEventListener, out: ArrayList<Renderer>) {}
            override fun buildMiscellaneousRenderers(context: android.content.Context, eventHandler: Handler,
                                                     extensionRendererMode: Int, out: ArrayList<Renderer>) {
                out.add(clock)
            }
        }
        val player = ExoPlayer.Builder(this, factory).build().also { player = it }
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
        player.setVideoFrameMetadataListener { presentationUs, releaseNs, _: Format, _ ->
            val handle = engine
            if (handle != 0L) {
                val loopUs = SpikeClip.CLIP_SECONDS * 1_000_000
                var difference = (presentationUs - SpikeNative.mediaUsAt(handle, releaseNs) % loopUs) % loopUs
                if (difference > loopUs / 2) difference -= loopUs
                if (difference < -loopUs / 2) difference += loopUs
                offsets.add(difference / 1000.0)
            }
        }
        player.addListener(object : Player.Listener {
            private var ready = false
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) ready = true
                if (state == Player.STATE_BUFFERING && ready) rebuffers++
            }
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (engine != 0L) SpikeNative.setPlaying(engine, isPlaying)
            }
            override fun onPlayerError(error: PlaybackException) = fail("player error ${error.errorCodeName}")
        })
        player.setMediaItem(MediaItem.Builder().setUri(Uri.fromFile(video))
            .setClippingConfiguration(MediaItem.ClippingConfiguration.Builder()
                .setEndPositionMs(SpikeClip.CLIP_SECONDS * 1000).build())
            .build())
        player.repeatMode = Player.REPEAT_MODE_ONE
        surface?.let(player::setVideoSurface)
        player.prepare()
        player.play()
        startedAtMs = android.os.SystemClock.elapsedRealtime()
        startBattery = report?.device(JSONObject())?.getInt("batteryPercent") ?: -1
        main.postDelayed(::sample, 5000)
    }

    private fun figures(): JSONObject {
        val out = JSONObject(SpikeNative.stats(engine))
        player?.videoDecoderCounters?.let {
            it.ensureUpdated()
            out.put("videoFrames", it.renderedOutputBufferCount).put("droppedFrames", it.droppedBufferCount)
                .put("maxConsecutiveDropped", it.maxConsecutiveDroppedBufferCount)
        }
        player?.videoFormat?.let { out.put("videoWidth", it.width).put("videoHeight", it.height) }
        gpu?.let { out.put("gpuPassMs", it.lastMs.toDouble()).put("gpuPassesPerSecond", it.passesPerSecond.toDouble()) }
        out.put("avOffset", offsets.json()).put("rebuffers", rebuffers).put("positionMs", player?.currentPosition ?: 0)
        return report!!.device(out)
    }

    private fun sample() {
        if (finished || engine == 0L) return
        report?.line("sample", figures())
        if (android.os.SystemClock.elapsedRealtime() - startedAtMs >= durationMs) {
            report?.line("summary", figures().put("seconds", (android.os.SystemClock.elapsedRealtime() - startedAtMs) / 1000)
                .put("startBatteryPercent", startBattery).put("worstThermalStatus", worstThermal))
            end()
            return
        }
        main.postDelayed(::sample, 5000)
    }

    private fun fail(reason: String) {
        if (finished) return
        Log.e("ConvolutionObjAudio", "spike_failed")
        report?.line("error", JSONObject().put("reason", reason))
        end()
    }

    private fun end() {
        finished = true
        release()
        finish()
    }

    private fun release() {
        main.removeCallbacksAndMessages(null)
        gpu?.stop(); gpu = null
        player?.release(); player = null
        // After the player: its renderer and frame listener call into the engine.
        if (engine != 0L) { SpikeNative.stop(engine); engine = 0 }
    }

    override fun registerPanels(): List<PanelRegistration> = listOf(
        VideoSurfacePanelRegistration(R.id.quest_video,
            surfaceConsumer = { _, video -> runOnUiThread { surface = video; player?.setVideoSurface(video) } },
            settingsCreator = {
                MediaPanelSettings(
                    shape = QuadShapeOptions(SCREEN_WIDTH, SCREEN_HEIGHT),
                    display = PixelDisplayOptions(3840, 2160),
                    style = PanelStyleOptions(R.style.QuestPanelTransparent))
            }))

    override fun onSceneReady() {
        super.onSceneReady()
        scene.setReferenceSpace(ReferenceSpace.LOCAL_FLOOR)
        scene.enablePassthrough(true)
        scene.setViewOrigin(0f, 0f, 0f, 0f)
        val screen = Entity.create(Panel(R.id.quest_video), PanelDimensions(Vector2(SCREEN_WIDTH, SCREEN_HEIGHT)), Transform())
        systemManager.registerSystem(object : SystemBase() {
            private var anchor = FloatArray(7)
            override fun execute() {
                val head = Query.where { has(AvatarAttachment.id) }
                    .filter { isLocal() and by(AvatarAttachment.typeData).isEqualTo("head") }.eval().firstOrNull() ?: return
                val listener = head.getComponent<Transform>().transform
                if (!placed && listener.t.y != 0f) {
                    // The screen, and the room behind the sound, face where the viewer faces now.
                    val yaw = listener.q.removePitchAndRoll()
                    screen.setComponent(Transform(Pose(listener.t + yaw * Vector3(0f, .15f, 2f), yaw)))
                    anchor = floatArrayOf(listener.t.x, listener.t.y, listener.t.z, yaw.x, yaw.y, yaw.z, yaw.w)
                    placed = true
                    report?.line("placed")
                }
                val handle = engine
                if (placed && handle != 0L) SpikeNative.setPose(handle,
                    floatArrayOf(listener.t.x, listener.t.y, listener.t.z, listener.q.x, listener.q.y, listener.q.z, listener.q.w), anchor)
            }
        })
    }

    override fun onRecenter(isUserInitiated: Boolean) {
        super.onRecenter(isUserInitiated)
        placed = false
        report?.line("recentre")
    }

    override fun onPause() {
        if (!finished) { report?.line("paused"); player?.pause() }
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (!finished && player != null) { report?.line("resumed"); player?.play() }
    }

    override fun onDestroy() {
        finished = true
        release()
        loader.shutdown()
        getSystemService(PowerManager::class.java).removeThermalStatusListener(thermal)
        super.onDestroy()
    }
}
