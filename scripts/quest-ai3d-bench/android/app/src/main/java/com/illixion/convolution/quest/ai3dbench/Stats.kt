package com.illixion.convolution.quest.ai3dbench

import org.json.JSONObject

/** Millisecond samples summed up as p50, p95 and p99. */
class Stats {
    private val values = ArrayList<Double>()
    fun add(value: Double) { values.add(value) }
    val count: Int get() = values.size
    fun clear() = values.clear()

    private fun at(sorted: List<Double>, p: Double) = sorted[((sorted.size - 1) * p).toInt()]

    fun put(row: JSONObject, name: String) {
        if (values.isEmpty()) return
        val sorted = values.sorted()
        row.put("${name}_p50", at(sorted, 0.5)).put("${name}_p95", at(sorted, 0.95)).put("${name}_p99", at(sorted, 0.99))
    }
}
