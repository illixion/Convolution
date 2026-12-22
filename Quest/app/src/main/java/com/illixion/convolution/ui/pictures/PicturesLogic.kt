package com.illixion.convolution.ui.pictures

import com.illixion.convolution.data.CoreError
import com.illixion.convolution.data.StashPicture
import com.illixion.convolution.data.StashSort

/** One order a grid can be shown in. */
data class SortChoice(val sort: StashSort, val descending: Boolean)

/**
 * The orders the sort menu offers. Random is left out: without a seed the
 * server reshuffles for every page, so pages would repeat and skip pictures.
 */
val SORT_CHOICES = listOf(StashSort.Added, StashSort.Date, StashSort.Title, StashSort.Rating, StashSort.Size)
    .flatMap { sort ->
        val first = sort != StashSort.Title // Titles read A to Z first; the rest newest, best or largest.
        listOf(SortChoice(sort, first), SortChoice(sort, !first))
    }

/** Why a list could not be read, as far as the person can act on it. */
enum class LoadFailure { Unreachable, Refused, Other }

fun loadFailure(error: CoreError): LoadFailure = when (error.code) {
    "network", "timeout" -> LoadFailure.Unreachable
    "http_401", "http_403" -> LoadFailure.Refused
    else -> LoadFailure.Other
}

/** Width over height, or 1 when Stash has no size for the picture. */
fun StashPicture.aspect(): Float = if (width > 0 && height > 0) width.toFloat() / height else 1f

/** The search box's width in a header of this width: what the title and the buttons leave. */
fun searchFieldWidth(contentWidth: Float): Float = (contentWidth - 440f).coerceIn(160f, 320f)
