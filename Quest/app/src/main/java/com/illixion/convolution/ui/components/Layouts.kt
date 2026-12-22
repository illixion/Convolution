package com.illixion.convolution.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/**
 * A page: a 64 dp header with Back, the title and actions, over content that
 * scrolls on its own. Keeps the screen's test tag on the page.
 */
@Composable
fun ScreenScaffold(
    title: String,
    modifier: Modifier = Modifier,
    onBack: (() -> Unit)? = null,
    tag: String? = null,
    actions: @Composable RowScope.() -> Unit = {},
    content: @Composable BoxScope.() -> Unit,
) {
    Column(modifier.fillMaxSize().let { if (tag != null) it.testTag(tag) else it }) {
        Row(Modifier.fillMaxWidth().height(64.dp).padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            onBack?.let {
                IconAction(Icons.Regular.ArrowLeft, onClick = it, contentDescription = stringResource(R.string.common_back),
                    modifier = Modifier.testTag("page-back"), style = ButtonStyle.Secondary)
            }
            Text(title, Modifier.weight(1f).padding(start = if (onBack == null) 8.dp else 0.dp),
                style = UiSetTheme.typography.headline, maxLines = 1, overflow = TextOverflow.Ellipsis)
            actions()
        }
        Box(Modifier.weight(1f).fillMaxWidth(), content = content)
    }
}

/** A section title above its content. */
@Composable
fun SectionHeader(title: String, modifier: Modifier = Modifier, actions: @Composable RowScope.() -> Unit = {}) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(title, Modifier.weight(1f), style = UiSetTheme.typography.title, maxLines = 1,
            overflow = TextOverflow.Ellipsis)
        actions()
    }
}

/** A titled row of cards that scrolls sideways. */
@Composable
fun Shelf(
    title: String,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(horizontal = Layout.gutter),
    actions: @Composable RowScope.() -> Unit = {},
    content: LazyListScope.() -> Unit,
) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        SectionHeader(title, Modifier.padding(horizontal = Layout.gutter), actions)
        LazyRow(contentPadding = contentPadding, horizontalArrangement = Arrangement.spacedBy(Layout.cardGap),
            content = content)
    }
}

/** Calls [onNearEnd] when the last few items come into view. */
@Composable
fun NearEnd(state: LazyGridState, buffer: Int = 6, onNearEnd: () -> Unit) {
    val callback by rememberUpdatedState(onNearEnd)
    LaunchedEffect(state) {
        snapshotFlow {
            val layout = state.layoutInfo
            val last = layout.visibleItemsInfo.lastOrNull()?.index ?: -1
            // The count comes along so a page that didn't fill the grid asks again.
            if (last >= 0 && last >= layout.totalItemsCount - 1 - buffer) layout.totalItemsCount else -1
        }.collect { if (it >= 0) callback() }
    }
}

/** A grid of cards of at least [minCell] each, paging as it is scrolled. */
@Composable
fun MediaGrid(
    minCell: Dp,
    modifier: Modifier = Modifier,
    state: LazyGridState = rememberLazyGridState(),
    contentPadding: PaddingValues = PaddingValues(horizontal = Layout.gutter, vertical = 8.dp),
    onNearEnd: (() -> Unit)? = null,
    content: LazyGridScope.() -> Unit,
) {
    onNearEnd?.let { NearEnd(state, onNearEnd = it) }
    LazyVerticalGrid(GridCells.Adaptive(minCell), modifier.fillMaxSize(), state,
        contentPadding = contentPadding, horizontalArrangement = Arrangement.spacedBy(Layout.cardGap),
        verticalArrangement = Arrangement.spacedBy(Layout.cardGap), content = content)
}
