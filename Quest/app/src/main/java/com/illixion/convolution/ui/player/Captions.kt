package com.illixion.convolution.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.data.SubtitleSize
import com.illixion.convolution.ui.theme.CaptionColors
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** The session's bottom and top captions over the picture. [bottomInset] keeps them clear of the controls. */
@Composable
fun BoxScope.Captions(session: PlaybackSession, size: SubtitleSize, bottomInset: Dp = 0.dp) {
    var bottom by remember(session) { mutableStateOf("") }
    var top by remember(session) { mutableStateOf("") }
    LaunchedEffect(session) {
        while (true) {
            bottom = session.bottomCaption()
            top = session.topCaption()
            delay(50)
        }
    }
    if (bottom.isNotEmpty()) Caption(bottom, size,
        Modifier.align(Alignment.BottomCenter).padding(bottom = bottomInset).testTag("player-caption"))
    if (top.isNotEmpty()) Caption(top, size, Modifier.align(Alignment.TopCenter))
}

@Composable
private fun Caption(text: String, size: SubtitleSize, modifier: Modifier) {
    Box(modifier.padding(24.dp).clip(RoundedCornerShape(8.dp)).background(CaptionColors.background)) {
        Text(text, Modifier.padding(horizontal = 16.dp, vertical = 8.dp), color = CaptionColors.text,
            style = when (size) {
                SubtitleSize.Small -> UiSetTheme.typography.title
                SubtitleSize.Medium -> UiSetTheme.typography.headline
                SubtitleSize.Large -> UiSetTheme.typography.display
            }, textAlign = TextAlign.Center)
    }
}
