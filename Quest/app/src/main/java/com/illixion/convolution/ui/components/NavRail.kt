package com.illixion.convolution.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.background
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.graphics.vector.ImageVector
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.navigation.SideNavItem
import metavrx.uiset.compose.theme.UiSetTheme
import com.illixion.convolution.ui.theme.flat
import androidx.compose.ui.graphics.RectangleShape

/** A rail entry; [dot] marks something live, such as a title that is playing. */
data class RailItem(
    val key: String,
    val label: String,
    val icon: ImageVector,
    val selected: Boolean = false,
    val dot: Boolean = false,
)

val RailExpandedWidth = 200.dp
val RailCollapsedWidth = 80.dp

/**
 * The side rail: [items] from the top (scrolling where the window is short),
 * [pinned] at the bottom. Collapsed shows icons only.
 */
@Composable
fun NavRail(
    items: List<RailItem>,
    pinned: List<RailItem>,
    expanded: Boolean,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
    extra: @Composable ColumnScope.() -> Unit = {},
) {
    Surface(modifier.fillMaxHeight().width(if (expanded) RailExpandedWidth else RailCollapsedWidth).testTag("rail"),
        colors = panelColors(), shape = RectangleShape) {
        Column(Modifier.fillMaxHeight().padding(horizontal = 8.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                items.forEach { RailEntry(it, expanded) { onSelect(it.key) } }
                extra()
            }
            pinned.forEach { RailEntry(it, expanded) { onSelect(it.key) } }
        }
    }
}

/** One rail row, also for entries a caller adds below the destinations. */
@Composable
fun RailEntry(item: RailItem, expanded: Boolean, onClick: () -> Unit) {
    SideNavItem(
        icon = {
            Box {
                Icon(item.icon, contentDescription = if (expanded) null else item.label)
                if (item.dot) Box(Modifier.align(Alignment.TopEnd).size(8.dp).clip(CircleShape)
                    .background(UiSetTheme.colorScheme.accent.container.flat))
            }
        },
        onClick = onClick,
        primaryLabel = item.label,
        modifier = Modifier.testTag("rail-${item.key}").semantics { selected = item.selected },
        collapsed = !expanded,
        selected = item.selected,
    )
}
