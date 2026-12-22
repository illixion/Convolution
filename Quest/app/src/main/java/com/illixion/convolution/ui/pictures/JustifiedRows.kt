package com.illixion.convolution.ui.pictures

/**
 * Packs pictures of known aspect ratio into rows that fill the width: every cell
 * in a row has one height, widths follow each picture's own ratio. The Apple
 * app's `JustifiedRowLayout`, so both lay a sheet out the same way. Appending
 * pictures only changes the last, unfinished row, so paging never moves what is
 * above it.
 */
object JustifiedRows {
    data class Cell(val index: Int, val width: Float)

    /** [partial] is the last row when it did not reach the width: it keeps the target height. */
    data class Row(val cells: List<Cell>, val height: Float, val partial: Boolean)

    /** Panoramas and tall strips are clamped, so none becomes a sliver; the cell crops. */
    private const val MIN_ASPECT = 0.5f
    private const val MAX_ASPECT = 2.5f

    /** The preferred row height, shrunk in a narrow window so [minPerRow] squares still fit. */
    fun targetHeight(width: Float, preferred: Float, minPerRow: Int, spacing: Float): Float {
        if (width <= 0f || minPerRow <= 0) return preferred
        val fit = (width - spacing * (minPerRow - 1)) / minPerRow
        return maxOf(1f, minOf(preferred, fit))
    }

    fun rows(aspects: List<Float>, width: Float, targetHeight: Float, spacing: Float): List<Row> {
        if (width <= 0f || targetHeight <= 0f || aspects.isEmpty()) return emptyList()
        fun clamped(aspect: Float) =
            if (aspect.isFinite() && aspect > 0f) aspect.coerceIn(MIN_ASPECT, MAX_ASPECT) else 1f
        val rows = ArrayList<Row>()
        fun close(from: Int, to: Int, height: Float) {
            rows += Row((from until to).map { Cell(it, clamped(aspects[it]) * height) }, height, partial = false)
        }
        var start = 0
        var index = 0
        var sum = 0f
        while (index < aspects.size) {
            val aspect = clamped(aspects[index])
            sum += aspect
            val count = index - start + 1
            val height = (width - spacing * (count - 1)) / sum
            if (height <= targetHeight) {
                // Kept only if it lands closer to the target than stopping one picture earlier.
                if (count > 1) {
                    val without = (width - spacing * (count - 2)) / (sum - aspect)
                    if (kotlin.math.abs(without - targetHeight) < kotlin.math.abs(height - targetHeight)) {
                        close(start, index, without)
                        start = index
                        sum = 0f
                        continue // This picture starts the next row.
                    }
                }
                close(start, index + 1, height)
                start = index + 1
                sum = 0f
            }
            index++
        }
        if (start < aspects.size) {
            rows += Row((start until aspects.size).map { Cell(it, clamped(aspects[it]) * targetHeight) },
                targetHeight, partial = true)
        }
        return rows
    }
}
