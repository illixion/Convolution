package com.illixion.convolution.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem

/** "2024 · Series name · 118 min". */
@Composable
fun metadataLine(item: LibraryItem): String = listOfNotNull(
    item.year.takeIf { it > 0 }?.toString(),
    item.seriesName.takeIf { item.type == ItemType.Episode && it.isNotEmpty() },
    item.durationSeconds.takeIf { it > 0 }?.let { stringResource(R.string.common_minutes, maxOf(1, (it / 60).toInt()).toString()) },
).joinToString("  ·  ")

/** Facts worth a badge on a card. */
fun itemBadges(item: LibraryItem): List<String> = if (item.stereo != "Mono") listOf("3D") else emptyList()

/** How far into a title the person is, for a resume bar; null when not started. */
fun resumeFraction(item: LibraryItem): Float? =
    item.resumeSeconds?.takeIf { item.durationSeconds > 0 }?.let { (it / item.durationSeconds).toFloat() }

@Composable
fun downloadStatusText(entry: DownloadEntry): String = when (entry.status) {
    DownloadStatus.Queued -> stringResource(R.string.common_download_waiting)
    DownloadStatus.Running -> stringResource(R.string.common_downloading,
        (if (entry.totalBytes > 0) (entry.bytesDownloaded * 100 / entry.totalBytes).toInt() else 0).toString())
    DownloadStatus.Ready -> stringResource(R.string.common_download_ready)
    DownloadStatus.Failed -> stringResource(R.string.common_download_failed)
}
