package com.illixion.convolution.spike

/**
 * How many whole loops the engine's unwrapped clock ([heardUs]) is past the
 * player's position in the current period ([wantedUs]), or null if they are
 * more than [toleranceUs] apart whatever the loop count, which is a real seek.
 */
internal fun loopTurns(heardUs: Long, wantedUs: Long, loopUs: Long, toleranceUs: Long = 500_000): Long? {
    val turns = Math.floorDiv(heardUs - wantedUs + loopUs / 2, loopUs)
    return turns.takeIf { it >= 0 && Math.abs(heardUs - wantedUs - it * loopUs) <= toleranceUs }
}
