package com.illixion.convolution

import android.content.Intent
import android.os.Bundle
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.setValue
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.player.WindowPlayer
import com.illixion.convolution.ui.theme.ConvolutionTheme
import org.json.JSONObject

/** The window player's host; its screen is ui/player/WindowPlayer. */
class HomePlayerActivity : ComponentActivity(), PlaybackSession.Host {
    private lateinit var session: PlaybackSession
    private var surface: SurfaceView? = null
    private var aspect by mutableFloatStateOf(16f / 9f)

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val plan = intent.getStringExtra("plan")
        val existing = if (plan == null) PlaybackSession.current() else PlaybackSession.open(this, JSONObject(plan))
        if (existing == null) {
            finish()
            return
        }
        session = existing
        // Older systems can still browse in Home; stereo falls back to the spatial presentation.
        if (session.packing() != 0 && !WindowStereo.supported() && session.error() == null) {
            switchToSpatial()
            return
        }
        setContent {
            ConvolutionTheme {
                WindowPlayer(session, this, aspect, onSurface = { surface = it }, switchToSpatial = ::switchToSpatial,
                    leave = { session.detach(this); finish() }, close = { session.close(); finish() })
            }
        }
    }

    private fun switchToSpatial() {
        session.detach(this)
        startActivity(Intent(this, SpatialPlayerActivity::class.java).setAction(Intent.ACTION_MAIN)
            .addCategory("com.oculus.intent.category.VR"))
        finish()
    }

    override fun picture(aspect: Float, layout: Int, ready: Boolean, width: Int, height: Int) { this.aspect = aspect }

    // The player watches NowPlaying for the error.
    override fun failed() {}

    override fun onPause() {
        if (::session.isInitialized) session.detach(this)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (::session.isInitialized) surface?.holder?.takeIf { it.surface.isValid }?.let {
            session.attach(this, it.surface, null)
            session.resumeVideo()
        }
    }

    override fun onDestroy() {
        if (::session.isInitialized) session.detach(this)
        super.onDestroy()
    }
}
