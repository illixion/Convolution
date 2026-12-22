package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.ArtworkKind
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.ui.components.Artwork
import com.illixion.convolution.ui.components.BadgeRow
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.flat
import com.illixion.convolution.ui.theme.opaqueBase
import java.util.Locale
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

private val HeroHeight = 220.dp

/**
 * A title's page: its artwork across the top and the rest scrolling under it.
 * Back sits over the artwork; a bar with the title appears once that has gone.
 */
@Composable
internal fun TitlePage(
    title: String,
    tag: String,
    onBack: () -> Unit,
    state: LazyListState = rememberLazyListState(),
    content: LazyListScope.() -> Unit,
) {
    val threshold = with(LocalDensity.current) { (HeroHeight - 64.dp).roundToPx() }
    val scrolled by remember(state) {
        derivedStateOf { state.firstVisibleItemIndex > 0 || state.firstVisibleItemScrollOffset > threshold }
    }
    Box(Modifier.fillMaxSize().testTag(tag)) {
        LazyColumn(Modifier.fillMaxSize(), state, contentPadding = PaddingValues(bottom = 32.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp), content = content)
        BackBar(title, scrolled, onBack)
    }
}

/** Back over the artwork, with the title behind it once [solid]. */
@Composable
internal fun BackBar(title: String, solid: Boolean, onBack: () -> Unit) {
    Row(Modifier.fillMaxWidth().height(64.dp).then(if (solid) Modifier.opaqueBase() else Modifier)
        .padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        IconAction(Icons.Regular.ArrowLeft, stringResource(R.string.common_back), onBack,
            Modifier.testTag("page-back"), style = ButtonStyle.Secondary)
        if (solid) Text(title, Modifier.weight(1f), style = UiSetTheme.typography.headline, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
    }
}

/**
 * The banner: [backdrop]'s artwork fading into the page, with the title and its
 * facts on it. Without a backdrop an episode shows its still and anything else
 * its poster.
 */
@Composable
internal fun Hero(
    library: LibraryApi,
    item: LibraryItem,
    backdrop: LibraryItem,
    title: String,
    facts: String,
    badges: List<String>,
) {
    val background = UiSetTheme.colorScheme.background.container.flat
    val still = backdrop.backdropTag == null && item.type == ItemType.Episode && item.hasPoster
    Box(Modifier.fillMaxWidth().height(HeroHeight)) {
        when {
            backdrop.backdropTag != null ->
                Artwork(library, backdrop, Modifier.fillMaxSize(), ArtworkKind.Backdrop, maxWidth = 1280)
            still -> Artwork(library, item, Modifier.fillMaxSize(), maxWidth = 1280)
            else -> Box(Modifier.fillMaxSize().background(UiSetTheme.colorScheme.surfaceVariant.container.flat))
        }
        // Keeps the words readable over any picture, and joins the banner to the page.
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(
            0f to Color.Transparent, 0.45f to background.copy(alpha = 0.5f), 1f to background.copy(alpha = 1f))))
        Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.Bottom) {
            if (backdrop.backdropTag == null && !still && item.hasPoster) {
                Artwork(library, item, Modifier.width(96.dp).height(144.dp).clip(RoundedCornerShape(12.dp)))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, style = UiSetTheme.typography.headline, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (facts.isNotEmpty()) Text(facts, style = UiSetTheme.typography.bodySmall, maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                if (badges.isNotEmpty()) BadgeRow(badges, Modifier.testTag("detail-badges"))
            }
        }
    }
}

@Composable
internal fun episodeLabel(item: LibraryItem): String? =
    if (item.type != ItemType.Episode || (item.seasonNumber == 0 && item.episodeNumber == 0)) null
    else stringResource(R.string.detail_episode_label, item.seasonNumber.toString(), item.episodeNumber.toString())

@Composable
internal fun runtimeText(seconds: Double): String? = seconds.takeIf { it > 0 }?.let {
    stringResource(R.string.common_minutes, maxOf(1, (it / 60).toInt()).toString())
}

internal fun ratingText(rating: Double): String = String.format(Locale.getDefault(), "%.1f", rating)

/** "2026 · 10 min · PG · ★ 7.4", led by the episode and series for an episode. */
@Composable
internal fun titleFacts(item: LibraryItem): String = listOfNotNull(
    episodeLabel(item),
    item.seriesName.takeIf { item.type == ItemType.Episode && it.isNotEmpty() },
    item.year.takeIf { it > 0 }?.toString(),
    runtimeText(item.durationSeconds).takeIf { item.type != ItemType.Series },
    item.officialRating?.takeIf { it.isNotEmpty() },
    item.communityRating?.takeIf { it > 0 }?.let { stringResource(R.string.detail_star_rating, ratingText(it)) },
).joinToString("  ·  ")

@Composable
internal fun badgeWords(badges: List<DetailBadge>): List<String> {
    val threeD = stringResource(R.string.common_3d)
    val objects = stringResource(R.string.common_object_audio)
    return badges.map {
        when (it) {
            is DetailBadge.Fact -> it.text
            DetailBadge.ThreeD -> threeD
            DetailBadge.ObjectAudio -> objects
        }
    }
}
