package com.illixion.convolution.ui.viewer

import com.illixion.convolution.data.AI3DUnavailable
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dSource
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dStep
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ViewerLogicTest {
    private val bytes = 100L

    private fun state(
        supports: Boolean = true,
        wanted: Boolean = false,
        conversion: Ai3dState? = null,
        installed: Boolean = true,
        download: ModelDownload = ModelDownload.Idle,
    ) = viewerAi3d(supports, wanted, conversion, installed, download, bytes)

    @Test
    fun controlFollowsTheModelAndTheConversion() {
        assertEquals(Ai3dState.Available, state())
        assertEquals(Ai3dState.NeedsModel(bytes), state(installed = false))
        assertEquals(Ai3dState.Preparing(Ai3dStep.EstimatingDepth), state(wanted = true))
        assertEquals(Ai3dState.Preparing(Ai3dStep.DownloadingModel), state(wanted = true, installed = false))
        val ready = Ai3dState.Ready(Ai3dSource.OnDevice)
        assertEquals(ready, state(wanted = true, conversion = ready))
        // A download started from the model panel shows on the control while the picture stays 2D.
        assertEquals(Ai3dState.Preparing(Ai3dStep.DownloadingModel, 0.5f),
            state(installed = false, download = ModelDownload.Running(0.5f)))
        // A failed download from the panel doesn't disable the control.
        assertEquals(Ai3dState.NeedsModel(bytes),
            state(installed = false, download = ModelDownload.Failed(AI3DUnavailable.DownloadFailed)))
    }

    @Test
    fun anOldHeadsetCanOnlyBeToldSo() {
        val unavailable = Ai3dState.Unavailable(Ai3dReason.HeadsetSoftware)
        assertEquals(unavailable, state(supports = false))
        assertEquals(unavailable, state(supports = false, wanted = true))
        assertFalse(canRetry(unavailable))
    }

    @Test
    fun onlyFailuresThatCanPassOfferToTryAgain() {
        assertTrue(canRetry(Ai3dState.Unavailable(Ai3dReason.Failed)))
        assertTrue(canRetry(Ai3dState.Unavailable(Ai3dReason.DownloadFailed)))
        assertTrue(canRetry(Ai3dState.Unavailable(Ai3dReason.NotEnoughSpace)))
        assertFalse(canRetry(Ai3dState.Available))
    }

    @Test
    fun threeDOpensOnlyWhereNothingHasToBeAskedFirst() {
        assertTrue(startsIn3d(true, true, asked = true, slideshow = false, false, false))
        assertTrue(startsIn3d(true, true, asked = false, slideshow = false, photosDefault = true, false))
        assertFalse(startsIn3d(true, true, asked = false, slideshow = true, photosDefault = true, slideshowDefault = false))
        assertTrue(startsIn3d(true, true, asked = false, slideshow = true, false, slideshowDefault = true))
        assertFalse(startsIn3d(true, installed = false, asked = true, slideshow = false, true, true))
        assertFalse(startsIn3d(false, true, asked = true, slideshow = false, true, true))
    }

    @Test
    fun adjustmentsOnlyApplyToThePictureInTwoD() {
        assertFalse(adjustmentsBlocked(false, Ai3dState.Available))
        assertTrue(adjustmentsBlocked(true, Ai3dState.Preparing(Ai3dStep.EstimatingDepth)))
        assertTrue(adjustmentsBlocked(true, Ai3dState.Ready(Ai3dSource.OnDevice)))
        assertFalse(adjustmentsBlocked(true, Ai3dState.Unavailable(Ai3dReason.Failed)))
        assertFalse(adjustmentsBlocked(true, Ai3dState.NeedsModel(bytes)))
    }

    @Test
    fun backStopsASlideshowStartedFromTheViewer() {
        assertEquals(ViewerBack.StopSlideshow, backAction(inSlideshow = true, openedAsSlideshow = false))
        assertEquals(ViewerBack.Leave, backAction(inSlideshow = true, openedAsSlideshow = true))
        assertEquals(ViewerBack.Leave, backAction(inSlideshow = false, openedAsSlideshow = false))
    }

    @Test
    fun steppingAsksForTheNextPageAtTheEndOfTheLoadedOnes() {
        assertEquals(Step.Show(1), step(0, 3, canLoadMore = false, delta = 1))
        assertEquals(Step.Show(1), step(2, 3, canLoadMore = false, delta = -1))
        assertEquals(Step.Stay, step(0, 3, canLoadMore = true, delta = -1))
        assertEquals(Step.LoadMore, step(2, 3, canLoadMore = true, delta = 1))
        assertEquals(Step.Stay, step(2, 3, canLoadMore = false, delta = 1))
        assertEquals(Step.Stay, step(-1, 0, canLoadMore = true, delta = 1))
    }

    @Test
    fun aSidewaysSwipeStepsAndAWobbleDoesNot() {
        assertEquals(1, swipeStep(-100f, 10f, 72f))
        assertEquals(-1, swipeStep(100f, -10f, 72f))
        assertEquals(0, swipeStep(50f, 0f, 72f))
        assertEquals(0, swipeStep(100f, 90f, 72f))
    }

    @Test
    fun oneThumbstickPushIsOnePicture() {
        val steps = ScrollSteps(threshold = 1f, restMillis = 350)
        assertEquals(0, steps.add(0.4f, 0))
        assertEquals(0, steps.add(0.4f, 10))
        assertEquals(1, steps.add(0.4f, 20))
        // Still pushing: resting.
        assertEquals(0, steps.add(5f, 100))
        assertEquals(1, steps.add(1f, 400))
        assertEquals(-1, steps.add(-1f, 800))
        // A change of direction starts the sum over.
        assertEquals(0, steps.add(0.9f, 1200))
        assertEquals(0, steps.add(-0.9f, 1210))
    }

    @Test
    fun datesAreReadAndAnythingElseIsLeftAsItCame() {
        assertEquals("Oct 1, 2026", formatDate("2026-10-01", Locale.US))
        assertEquals("Dec 22, 2026", formatDate("2026-12-22T15:00:00Z", Locale.US))
        assertEquals("sometime", formatDate("sometime", Locale.US))
    }

    @Test
    fun aReducedPictureIsNoticed() {
        assertTrue(reducedOnDecode(6000, 4000, 3000, 2000))
        assertFalse(reducedOnDecode(3000, 2000, 3000, 2000))
        // A rotated decode has the same long side.
        assertFalse(reducedOnDecode(2000, 3000, 3000, 2000))
        assertFalse(reducedOnDecode(0, 0, 100, 100))
    }

    @Test
    fun theDebugSwitchHasEveryState() {
        val states = debugStates(bytes)
        val kinds = states.mapNotNull { it.second }
        assertEquals(Ai3dReason.entries.size, kinds.count { it is Ai3dState.Unavailable })
        assertEquals(Ai3dStep.entries.toSet(),
            kinds.filterIsInstance<Ai3dState.Preparing>().map { it.step }.toSet())
        assertTrue(kinds.any { it is Ai3dState.NeedsModel })
        assertTrue(kinds.any { it is Ai3dState.Ready })
        assertTrue(kinds.contains(Ai3dState.Available))
        assertEquals(states.size, states.map { it.first }.distinct().size)
    }
}
