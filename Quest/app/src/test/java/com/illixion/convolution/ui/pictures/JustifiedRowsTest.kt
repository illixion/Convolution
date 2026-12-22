package com.illixion.convolution.ui.pictures

import org.junit.Assert.*
import org.junit.Test

class JustifiedRowsTest {
    private fun widthOf(row: JustifiedRows.Row, spacing: Float) =
        row.cells.sumOf { it.width.toDouble() }.toFloat() + spacing * (row.cells.size - 1)

    @Test fun everyFullRowFillsTheWidthAndEveryPictureAppearsOnce() {
        val aspects = listOf(1.5f, 0.67f, 1f, 1.78f, 0.56f, 1.33f, 1.5f, 1.5f, 1f, 0.75f, 2f)
        val rows = JustifiedRows.rows(aspects, width = 800f, targetHeight = 170f, spacing = 16f)
        assertEquals(aspects.indices.toList(), rows.flatMap { row -> row.cells.map { it.index } })
        rows.filterNot { it.partial }.forEach { assertEquals(800f, widthOf(it, 16f), 0.5f) }
        rows.forEach { assertTrue("row height ${it.height}", it.height in 100f..260f) }
    }

    @Test fun aLoneTrailingPictureKeepsTheTargetHeight() {
        val rows = JustifiedRows.rows(listOf(1f), width = 800f, targetHeight = 170f, spacing = 16f)
        assertTrue(rows.single().partial)
        assertEquals(170f, rows.single().height, 0f)
        assertEquals(170f, rows.single().cells.single().width, 0f)
    }

    @Test fun appendingAPageOnlyChangesTheUnfinishedRow() {
        val first = List(17) { if (it % 3 == 0) 1.5f else 0.7f }
        val before = JustifiedRows.rows(first, 700f, 160f, 8f)
        val after = JustifiedRows.rows(first + List(9) { 1.33f }, 700f, 160f, 8f)
        val kept = before.filterNot { it.partial }
        assertEquals(kept, after.take(kept.size))
    }

    @Test fun extremeAndMissingRatiosNeverMakeSlivers() {
        val rows = JustifiedRows.rows(listOf(20f, 0.05f, Float.NaN, 0f, -3f), 800f, 170f, 16f)
        rows.forEach { row -> row.cells.forEach { assertTrue("width ${it.width}", it.width >= row.height * 0.49f) } }
        assertEquals(5, rows.sumOf { it.cells.size })
    }

    @Test fun nothingComesOfNothing() {
        assertTrue(JustifiedRows.rows(emptyList(), 800f, 170f, 16f).isEmpty())
        assertTrue(JustifiedRows.rows(listOf(1f), 0f, 170f, 16f).isEmpty())
    }

    @Test fun aNarrowWindowShrinksRowsToKeepThreePerRow() {
        assertEquals(170f, JustifiedRows.targetHeight(1000f, 170f, 3, 16f), 0f)
        assertEquals((320f - 32f) / 3, JustifiedRows.targetHeight(320f, 170f, 3, 16f), 0.001f)
    }
}
