package com.illixion.convolution.ui.components

import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.QualityReason
import com.illixion.convolution.data.StreamQuality
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class StepDownTest {
    private fun change(reason: QualityReason, at: Long, applied: Boolean = true) =
        QualityEvent(StreamQuality.Original, StreamQuality.Auto, reason, applied, at)

    @Test fun aForcedStepIsSaidUntilDismissed() {
        val forced = change(QualityReason.Stalled, 5)
        assertEquals(forced, stepDownToSay(listOf(forced), 0))
        assertNull(stepDownToSay(listOf(forced), 5))
    }

    @Test fun aLaterChoiceOrProposalHidesIt() {
        val forced = change(QualityReason.Stalled, 5)
        assertNull(stepDownToSay(listOf(forced, change(QualityReason.Chosen, 6)), 0))
        assertNull(stepDownToSay(listOf(change(QualityReason.Stalled, 5, applied = false)), 0))
        assertNull(stepDownToSay(emptyList(), 0))
    }
}
