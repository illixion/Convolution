package com.illixion.convolution.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.ui.theme.Layout
import kotlinx.coroutines.delay
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.input.SearchBar
import metavrx.uiset.compose.input.TextField
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons
import com.illixion.convolution.ui.theme.flat

/**
 * The search box of a list: searches as it is typed (350 ms after the last
 * key) and at once on the keyboard's search key. There is no separate button.
 */
@Composable
fun SearchField(
    query: String,
    onQueryChange: (String) -> Unit,
    onSearch: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
) {
    val search by rememberUpdatedState(onSearch)
    // Coming back to the page must not search again.
    var sent by rememberSaveable { mutableStateOf(query) }
    LaunchedEffect(query) {
        if (query == sent) return@LaunchedEffect
        delay(350)
        sent = query
        search(query)
    }
    SearchBar(query = query, onQueryChange = onQueryChange, modifier = modifier.testTag("search-field"),
        placeholder = placeholder, onSearch = {
            sent = query
            search(query)
        })
}

/** A labelled text field. */
@Composable
fun FormField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    keyboardType: KeyboardType = KeyboardType.Text,
    supportingText: String? = null,
    tag: String? = null,
) {
    TextField(value = value, label = label, onValueChange = onValueChange,
        modifier = modifier.fillMaxWidth().let { if (tag != null) it.testTag(tag) else it },
        supportingText = supportingText, singleLine = true, keyboardType = keyboardType)
}

/**
 * A masked field with a show button. The UI Set's text field can't mask, so
 * this draws the same shape from the theme.
 */
@Composable
fun SecureFormField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    onSubmit: () -> Unit = {},
    tag: String? = null,
) {
    var visible by remember { mutableStateOf(false) }
    val colors = UiSetTheme.colorScheme.surfaceVariant
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, style = UiSetTheme.typography.bodySmallStrong)
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp))
            .background(colors.container.flat).heightIn(min = Layout.minTarget)
            .padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                BasicTextField(value = value, onValueChange = onValueChange,
                    modifier = Modifier.fillMaxWidth().let { if (tag != null) it.testTag(tag) else it },
                    singleLine = true,
                    textStyle = UiSetTheme.typography.body.copy(color = colors.content.primary),
                    cursorBrush = SolidColor(colors.content.primary),
                    visualTransformation = if (visible) VisualTransformation.None else PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { onSubmit() }))
            }
            IconAction(if (visible) Icons.Regular.PasswordVisible else Icons.Regular.Password,
                onClick = { visible = !visible },
                contentDescription = stringResource(
                    if (visible) R.string.common_hide_password else R.string.common_show_password),
                style = ButtonStyle.Secondary)
        }
    }
}
