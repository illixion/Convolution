package com.illixion.convolution.ui.player

import android.view.SurfaceHolder
import android.view.SurfaceView
import android.util.Log
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.QualityBanner
import com.illixion.convolution.ui.components.WindowStereo
import metavrx.uiset.compose.theme.UiSetTheme
import com.illixion.convolution.ui.theme.flat

/** The player in a window: picture, captions and errors over it, transport under it. */
@Composable
fun WindowPlayer(
    session: PlaybackSession,
    host: PlaybackSession.Host,
    aspect: Float,
    onSurface: (SurfaceView) -> Unit,
    switchToSpatial: () -> Unit,
    leave: () -> Unit,
    close: () -> Unit,
) {
    Column(Modifier.fillMaxSize().background(UiSetTheme.colorScheme.background.container.flat)
        .padding(12.dp)) {
        Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(Modifier.aspectRatio(aspect)) {
                AndroidView(modifier = Modifier.fillMaxSize().testTag("player-video"), factory = { context ->
                    SurfaceView(context).also { view ->
                        onSurface(view)
                        WindowStereo.apply(view, session.packing())
                        view.holder.setFixedSize(session.videoWidth(), session.videoHeight())
                        view.holder.addCallback(object : SurfaceHolder.Callback {
                            override fun surfaceCreated(holder: SurfaceHolder) {
                                session.attach(host, holder.surface, null)
                                session.resumeVideo()
                                Log.i("ConvolutionPanels", "home_surface_ready stereo=" + (session.packing() != 0))
                            }
                            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
                            override fun surfaceDestroyed(holder: SurfaceHolder) { session.detach(host) }
                        })
                    }
                })
                Captions(session)
            }
            val playing by NowPlaying.state.collectAsState()
            playing?.let { now ->
                QualityBanner(now.events, now.proposal, onAccept = session::acceptProposal,
                    onReject = session::dismissProposal,
                    onRestore = { quality: StreamQuality -> session.selectQuality(quality.wire) },
                    modifier = Modifier.align(Alignment.TopCenter).widthIn(max = 720.dp).padding(12.dp))
                now.error?.let { error ->
                    PlaybackErrorCard(error, Modifier.align(Alignment.Center), session::retry,
                        session::convertOnServer, close)
                }
            }
        }
        PlayerControls(session, false, switchToSpatial, leave)
    }
}
