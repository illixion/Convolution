package com.illixion.convolution.spike

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LoopClockTest {
    private val loop = 60_000_000L

    @Test fun startAndLoopTransitionsKeepTheEngineRunning() {
        assertEquals(0L, loopTurns(0, 0, loop))
        // The next period starts while the engine's clock has just reached 60 s.
        assertEquals(1L, loopTurns(loop - 20_000, 10_000, loop))
        assertEquals(3L, loopTurns(3 * loop + 40_000, 15_000, loop))
        // Re-enabled while the last period is still playing out: the position is before the new one.
        assertEquals(1L, loopTurns(loop - 400_000, -400_000, loop))
    }

    @Test fun aSeekMovesIt() {
        assertNull(loopTurns(10_000_000, 30_000_000, loop))
        assertNull(loopTurns(2 * loop + 30_000_000, 0, loop))
    }
}
