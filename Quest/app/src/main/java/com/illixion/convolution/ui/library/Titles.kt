package com.illixion.convolution.ui.library

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.components.metadataLine

/** An episode's "Series  ·  S1 E2", from [code] when it has numbers; null when it has neither. */
fun episodeLine(item: LibraryItem, code: String?): String? =
    listOfNotNull(item.seriesName.takeIf { it.isNotEmpty() }, code.takeIf { item.episodeNumber > 0 })
        .joinToString("  ·  ").takeIf { it.isNotEmpty() }

/** The line under a title on a card: which episode it is, or the facts about it. */
@Composable
fun cardLine(item: LibraryItem): String {
    if (item.type != ItemType.Episode) return metadataLine(item)
    val code = stringResource(R.string.library_episode_code, item.seasonNumber.toString(), item.episodeNumber.toString())
    return episodeLine(item, code) ?: metadataLine(item)
}
