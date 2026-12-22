package com.illixion.convolution

import android.content.Intent
import android.os.Bundle
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.lifecycleScope
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.player.PlayerController
import com.illixion.convolution.ui.player.PresentationActions
import com.illixion.convolution.ui.player.WindowPlayer
import com.illixion.convolution.ui.theme.ConvolutionTheme
import metavrx.layout.compose.SpatialScene
import org.json.JSONObject

/** The window player's host; its screen is ui/player/WindowPlayer. */
class HomePlayerActivity : ComponentActivity(), PlaybackSession.Host {
    /** Replaced when the next episode takes over. */
    private var controller by mutableStateOf<PlayerController?>(null)
    private var surface: SurfaceView? = null

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val plan = intent.getStringExtra("plan")
        val existing = if (plan == null) PlaybackSession.current() else PlaybackSession.open(this, JSONObject(plan))
        if (existing == null) {
            finish()
            return
        }
        controller = controllerFor(existing)
        // Older systems can still browse in Home; stereo falls back to the spatial presentation.
        if (existing.packing() != 0 && !WindowStereo.supported() && existing.error() == null) {
            switchToSpatial()
            return
        }
        val presentation = PresentationActions(::switchToSpatial, leave = ::leave, close = ::close)
        setContent {
            SpatialScene(theme = { content -> ConvolutionTheme(content) }) {
                controller?.let { current ->
                    key(current) {
                        WindowPlayer(current, this@HomePlayerActivity, onSurface = { surface = it }, presentation)
                    }
                }
            }
        }
    }

    private fun controllerFor(session: PlaybackSession): PlayerController =
        PlayerController(this, session, lifecycleScope) {
            controller = PlaybackSession.current()?.let(::controllerFor)
            if (controller == null) finish()
        }

    private fun leave() {
        controller?.session?.detach(this)
        finish()
    }

    private fun close() {
        controller?.session?.close()
        finish()
    }

    private fun switchToSpatial() {
        controller?.session?.detach(this)
        startActivity(Intent(this, SpatialPlayerActivity::class.java).setAction(Intent.ACTION_MAIN)
            .addCategory("com.oculus.intent.category.VR"))
        finish()
    }

    override fun picture(aspect: Float, layout: Int, ready: Boolean, width: Int, height: Int) {
        controller?.picture(aspect, layout, ready, width, height)
    }

    // The player watches NowPlaying for the error.
    override fun failed() {}

    override fun onPause() {
        controller?.session?.detach(this)
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        val session = controller?.session ?: return
        surface?.holder?.takeIf { it.surface.isValid }?.let {
            session.attach(this, it.surface, null)
            session.resumeVideo()
        }
    }

    override fun onDestroy() {
        controller?.session?.detach(this)
        super.onDestroy()
    }
}
