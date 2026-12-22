package com.illixion.convolution.ui.components

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons
import com.illixion.convolution.ui.theme.flat

private val CardShape = RoundedCornerShape(12.dp)

/** A short fact on artwork or beside a title: 4K, HDR10, 3D, 5.1, Object audio. */
@Composable
fun FormatBadge(text: String, modifier: Modifier = Modifier, emphasis: Boolean = false) {
    val role = if (emphasis) UiSetTheme.colorScheme.accent else UiSetTheme.colorScheme.onMedia
    Box(modifier.clip(RoundedCornerShape(6.dp)).background(role.container.flat)
        .padding(horizontal = 8.dp, vertical = 2.dp)) {
        Text(text, style = UiSetTheme.typography.caption, color = role.content.primary, maxLines = 1)
    }
}

@Composable
fun BadgeRow(badges: List<String>, modifier: Modifier = Modifier) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(4.dp)) { badges.forEach { FormatBadge(it) } }
}

/** A thin resume bar along the bottom of artwork. */
@Composable
private fun BoxScope.ResumeBar(fraction: Float) {
    val colors = UiSetTheme.colorScheme.progress
    Box(Modifier.align(Alignment.BottomStart).fillMaxWidth().height(4.dp).background(colors.onMediaTrack)) {
        Box(Modifier.fillMaxWidth(fraction.coerceIn(0f, 1f)).height(4.dp).background(colors.onMediaIndicator))
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ArtCard(
    title: String,
    subtitle: String?,
    onClick: () -> Unit,
    width: Dp,
    height: Dp,
    modifier: Modifier,
    progress: Float?,
    badges: List<String>,
    watched: Boolean,
    downloaded: Boolean,
    onLongClick: (() -> Unit)?,
    art: @Composable BoxScope.() -> Unit,
) {
    // Artwork and labels are one target; a long press is for what else can be done.
    Column(modifier.width(width).clip(CardShape).combinedClickable(onClick = onClick, onLongClick = onLongClick)
        .padding(bottom = 4.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Surface(Modifier.size(width, height), shape = CardShape, colors = panelColors()) {
            Box(Modifier.fillMaxSize().clip(CardShape)) {
                art()
                if (badges.isNotEmpty()) BadgeRow(badges, Modifier.align(Alignment.TopStart).padding(6.dp))
                Row(Modifier.align(Alignment.TopEnd).padding(6.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (downloaded) Mark(Icons.Regular.Download, stringResource(R.string.common_downloaded))
                    if (watched) Mark(Icons.Regular.CheckAlt, stringResource(R.string.common_watched))
                }
                progress?.takeIf { it > 0f }?.let { ResumeBar(it) }
            }
        }
        Text(title, Modifier.padding(horizontal = 4.dp), style = UiSetTheme.typography.bodySmallStrong, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
        subtitle?.let {
            Text(it, Modifier.padding(horizontal = 4.dp), style = UiSetTheme.typography.caption, maxLines = 1,
                overflow = TextOverflow.Ellipsis, color = UiSetTheme.colorScheme.background.content.secondary)
        }
    }
}

@Composable
private fun Mark(icon: androidx.compose.ui.graphics.vector.ImageVector, description: String) {
    val role = UiSetTheme.colorScheme.onMedia
    Box(Modifier.clip(RoundedCornerShape(10.dp)).background(role.container.flat).padding(3.dp)) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(14.dp), tint = role.content.icon)
    }
}

@Composable
fun PosterCard(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    progress: Float? = null,
    badges: List<String> = emptyList(),
    watched: Boolean = false,
    downloaded: Boolean = false,
    width: Dp = 132.dp,
    onLongClick: (() -> Unit)? = null,
    art: @Composable BoxScope.() -> Unit,
) = ArtCard(title, subtitle, onClick, width, width * 1.5f, modifier.testTag("card-poster"), progress, badges,
    watched, downloaded, onLongClick, art)

@Composable
fun LandscapeCard(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    progress: Float? = null,
    badges: List<String> = emptyList(),
    watched: Boolean = false,
    downloaded: Boolean = false,
    width: Dp = 248.dp,
    onLongClick: (() -> Unit)? = null,
    art: @Composable BoxScope.() -> Unit,
) = ArtCard(title, subtitle, onClick, width, width * 140f / 248f, modifier.testTag("card-landscape"), progress,
    badges, watched, downloaded, onLongClick, art)

@Composable
fun AlbumCard(
    title: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    width: Dp = 180.dp,
    art: @Composable BoxScope.() -> Unit,
) = ArtCard(title, subtitle, onClick, width, width * 0.75f, modifier.testTag("card-album"), null, emptyList(),
    false, false, null, art)
