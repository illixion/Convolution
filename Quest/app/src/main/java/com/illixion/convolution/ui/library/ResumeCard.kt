package com.illixion.convolution.ui.library

import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import com.illixion.convolution.data.ArtworkKind
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.LandscapeCard
import com.illixion.convolution.ui.components.itemBadges
import com.illixion.convolution.ui.components.resumeFraction

/** The picture for a wide card: an episode's own still, or a movie's backdrop when it has one. */
fun wideArtwork(item: LibraryItem): ArtworkKind =
    if (item.type != ItemType.Episode && item.backdropTag != null) ArtworkKind.Backdrop else ArtworkKind.Poster

/** A wide card for a title that is partly watched, or an episode in a list. */
@Composable
fun WideCard(
    library: LibraryApi,
    item: LibraryItem,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    downloaded: Boolean = false,
    onLongClick: (() -> Unit)? = null,
    overlay: @Composable BoxScope.() -> Unit = {},
) {
    LandscapeCard(item.name, onClick, modifier, cardLine(item), resumeFraction(item), itemBadges(item), item.played,
        downloaded, onLongClick = onLongClick) {
        Artwork(library, item, Modifier.fillMaxSize(), kind = wideArtwork(item), maxWidth = 500)
        overlay()
    }
}
