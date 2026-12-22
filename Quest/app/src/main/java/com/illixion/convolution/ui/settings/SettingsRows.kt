package com.illixion.convolution.ui.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.panelColors
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** A group of rows in a section. */
@Composable
internal fun SettingsCard(title: String? = null, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Surface(modifier.fillMaxWidth(), colors = panelColors(), shape = RoundedCornerShape(16.dp)) {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            title?.let { Text(it, style = UiSetTheme.typography.title) }
            content()
        }
    }
}

/** A quieter line under a title, or a fact of its own. */
@Composable
internal fun Note(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = UiSetTheme.typography.bodySmall,
        color = UiSetTheme.colorScheme.surface.content.secondary)
}

/** Something that went wrong, in the theme's warning colour. */
@Composable
internal fun Problem(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = UiSetTheme.typography.bodySmall, color = UiSetTheme.colorScheme.negative.content)
}

/** A row that opens a picker: its title, what is chosen, and a chevron. */
@Composable
internal fun ValueRow(title: String, value: String, onClick: () -> Unit, modifier: Modifier = Modifier, summary: String? = null) {
    Row(modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).clickable(role = Role.Button, onClick = onClick)
        .heightIn(min = Layout.minTarget).padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = UiSetTheme.typography.label)
            summary?.let { Note(it) }
        }
        Text(value, style = UiSetTheme.typography.body)
        Icon(Icons.Regular.ChevronRight, contentDescription = null)
    }
}

/** Buttons that wrap rather than run off a narrow page. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun Actions(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    FlowRow(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) { content() }
}
