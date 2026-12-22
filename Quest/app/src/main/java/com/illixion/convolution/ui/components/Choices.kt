package com.illixion.convolution.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.theme.Layout
import kotlinx.collections.immutable.toPersistentList
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.control.Switch
import metavrx.uiset.compose.dialog.BasicDialog
import metavrx.uiset.compose.dialog.ChoiceListDialog
import metavrx.uiset.compose.dialog.ChoiceListDialogItem
import metavrx.uiset.compose.dialog.DialogAction
import metavrx.uiset.compose.dropdown.Dropdown
import metavrx.uiset.compose.dropdown.DropdownItem
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** A few exclusive choices side by side, the UI Set's segmented control. */
@Composable
fun SegmentedRow(
    options: List<String>,
    selected: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
    tag: String? = null,
    enabled: (Int) -> Boolean = { true },
) {
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        options.forEachIndexed { index, label ->
            LabelButton(label = label, onClick = { onSelect(index) }, enabled = enabled(index),
                style = if (index == selected) ButtonStyle.Primary else ButtonStyle.Secondary,
                modifier = if (tag != null) Modifier.testTag("$tag-$index") else Modifier)
        }
    }
}

/** One row of a picker: a track, a quality level, a view mode. */
@Composable
fun OptionRow(
    title: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    enabled: Boolean = true,
    /** Short facts beside the title, such as "Default" or "Object audio". */
    badges: List<String> = emptyList(),
) {
    // Not the UI Set's TextTileButton: it is a square tile, far too tall for a list.
    val colors = if (selected) UiSetTheme.colorScheme.selected else UiSetTheme.colorScheme.surface
    Row(modifier.fillMaxWidth().alpha(if (enabled) 1f else 0.5f).clip(RoundedCornerShape(16.dp))
        .background(colors.container.brush)
        .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onClick)
        .heightIn(min = Layout.minTarget).padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = UiSetTheme.typography.label, color = colors.content.primary)
            if (badges.isNotEmpty()) BadgeRow(badges, Modifier.padding(vertical = 2.dp))
            subtitle?.let { Text(it, style = UiSetTheme.typography.bodySmall, color = colors.content.secondary) }
        }
        if (selected) Icon(Icons.Regular.CheckAlt, contentDescription = null, tint = colors.content.primary)
    }
}

@Composable
fun ConfirmDialog(
    title: String,
    message: String,
    confirmLabel: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    destructive: Boolean = false,
    dismissLabel: String = stringResource(R.string.common_cancel),
) {
    BasicDialog(title = title, description = message,
        primaryAction = DialogAction(confirmLabel, onConfirm, destructive = destructive),
        onDismissRequest = onDismiss, secondaryAction = DialogAction(dismissLabel, onDismiss))
}

data class Choice(val key: String, val title: String, val subtitle: String? = null, val enabled: Boolean = true)

/** A list to pick one from; picking closes it. */
@Composable
fun ChoiceDialog(
    title: String,
    choices: List<Choice>,
    selected: String?,
    onSelect: (String) -> Unit,
    onDismiss: () -> Unit,
    message: String = "",
) {
    val items = choices.map { ChoiceListDialogItem(it.title, it.key, it.subtitle, it.enabled) }.toPersistentList()
    ChoiceListDialog(title = title, description = message, listHeader = "", items = items,
        selectedItem = items.firstOrNull { it.key == selected }, onItemSelected = { onSelect(it.key) },
        primaryAction = DialogAction(stringResource(R.string.common_cancel), onDismiss), onDismissRequest = onDismiss)
}

/** A preference that is on or off. */
@Composable
fun SettingSwitchRow(
    title: String,
    checked: Boolean,
    onChange: (Boolean) -> Unit,
    modifier: Modifier = Modifier,
    summary: String? = null,
    enabled: Boolean = true,
) {
    Row(modifier.fillMaxWidth().heightIn(min = Layout.minTarget).padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = UiSetTheme.typography.label)
            summary?.let {
                Text(it, style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.background.content.secondary)
            }
        }
        Switch(checked = checked, onCheckedChange = onChange, contentDescription = title, enabled = enabled)
    }
}

/** A preference with a list of values. */
@Composable
fun <T> SettingChoiceRow(
    title: String,
    options: List<Pair<T, String>>,
    selected: T,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier,
    summary: String? = null,
) {
    val items = options.mapIndexed { index, (_, label) -> DropdownItem(label, index.toString()) }.toPersistentList()
    Row(modifier.fillMaxWidth().heightIn(min = Layout.minTarget).padding(vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = UiSetTheme.typography.label)
            summary?.let {
                Text(it, style = UiSetTheme.typography.bodySmall,
                    color = UiSetTheme.colorScheme.background.content.secondary)
            }
        }
        Dropdown(items = items, onItemSelected = { item -> onSelect(options[item.key.toInt()].first) },
            modifier = Modifier.widthIn(max = 260.dp),
            selectedItem = items.getOrNull(options.indexOfFirst { it.first == selected }))
    }
}
