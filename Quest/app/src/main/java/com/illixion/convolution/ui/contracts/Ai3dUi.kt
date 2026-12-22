package com.illixion.convolution.ui.contracts

import com.illixion.convolution.data.AI3DState
import com.illixion.convolution.data.AI3DStep
import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.data.DepthSource

/** What the 2D | AI 3D control draws (spec §6). It never claims 3D while the picture is 2D. */
data class Ai3dUi(val wanted: Boolean, val state: Ai3dState)

sealed interface Ai3dState {
    /** Can start at once. */
    data object Available : Ai3dState
    /** The model has to be downloaded first; the control asks before starting. */
    data class NeedsModel(val bytes: Long) : Ai3dState
    data class Preparing(val step: Ai3dStep, val fraction: Float? = null) : Ai3dState
    data class Ready(val source: Ai3dSource) : Ai3dState
    data class Unavailable(val reason: Ai3dReason) : Ai3dState
}

enum class Ai3dStep { DownloadingModel, LoadingModel, EstimatingDepth, WaitingForAnalysisComputer }

enum class Ai3dSource { OnDevice, AnalysisComputer, Precomputed }

enum class Ai3dReason {
    AlreadyStereo, ImmersiveProjection,
    /** The headset's system software is older than stereo composition (Horizon SDK 207). */
    HeadsetSoftware,
    NotYetForVideo,
    /** A converted stream doesn't keep the file's timestamps. */
    ConvertedStream, NoAnalysisComputer, TooSlow, Failed,
    /** The depth model couldn't be downloaded, or doesn't fit. */
    DownloadFailed, NotEnoughSpace,
}

/** The size offered for the depth model when nothing has measured it. */
const val DEPTH_MODEL_BYTES = 100L * 1024 * 1024

fun ai3dUi(state: AI3DState, wanted: Boolean): Ai3dUi = Ai3dUi(
    wanted,
    when (state) {
        AI3DState.Off -> Ai3dState.Available
        is AI3DState.Preparing -> Ai3dState.Preparing(
            if (state.source == DepthSource.AnalysisComputer) Ai3dStep.WaitingForAnalysisComputer
            else when (state.step) {
                AI3DStep.DownloadingModel -> Ai3dStep.DownloadingModel
                AI3DStep.LoadingModel -> Ai3dStep.LoadingModel
                AI3DStep.EstimatingDepth, null -> Ai3dStep.EstimatingDepth
            }, state.fraction)
        is AI3DState.Ready -> Ai3dState.Ready(
            if (state.source == DepthSource.AnalysisComputer) Ai3dSource.AnalysisComputer else Ai3dSource.OnDevice)
        is AI3DState.Unavailable -> when (state.reason) {
            AI3DUnavailable.NotBuiltYet -> Ai3dState.Unavailable(Ai3dReason.NotYetForVideo)
            AI3DUnavailable.AlreadyStereo -> Ai3dState.Unavailable(Ai3dReason.AlreadyStereo)
            AI3DUnavailable.ModelNotInstalled -> Ai3dState.NeedsModel(DEPTH_MODEL_BYTES)
            AI3DUnavailable.NoAnalysisComputer -> Ai3dState.Unavailable(Ai3dReason.NoAnalysisComputer)
            AI3DUnavailable.ConvertedStream -> Ai3dState.Unavailable(Ai3dReason.ConvertedStream)
            AI3DUnavailable.DownloadFailed -> Ai3dState.Unavailable(Ai3dReason.DownloadFailed)
            AI3DUnavailable.NotEnoughSpace -> Ai3dState.Unavailable(Ai3dReason.NotEnoughSpace)
            AI3DUnavailable.Failed -> Ai3dState.Unavailable(Ai3dReason.Failed)
        }
    },
)
