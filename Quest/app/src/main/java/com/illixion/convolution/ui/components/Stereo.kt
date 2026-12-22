package com.illixion.convolution.ui.components

import android.view.SurfaceView
import metavr.view.SurfaceControlExt
import metavr.view.SurfaceViewExt
import metavrx.os.MetaVrOsSdkVersion

/**
 * Side by side and over/under pictures as real 3D in a window (Horizon SDK
 * 207). Kept behind the version guard so the OS classes are never loaded on an
 * older Horizon.
 */
object WindowStereo {
    fun supported() = MetaVrOsSdkVersion.isAtOrAbove(207)

    /** [packing] is PlaybackSession's: 1–2 side by side, 3–4 over and under. */
    fun apply(view: SurfaceView, packing: Int) {
        if (!supported()) return
        SurfaceViewExt.setStereoComposition(view, when (packing) {
            1, 2 -> SurfaceControlExt.STEREO_COMPOSITION_SIDE_BY_SIDE
            3, 4 -> SurfaceControlExt.STEREO_COMPOSITION_TOP_BOTTOM
            else -> SurfaceControlExt.STEREO_COMPOSITION_MONO
        })
    }
}
