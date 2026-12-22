package com.illixion.convolution.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.IconButton

/** An icon-only button. The description is its spoken and test name. */
@Composable
fun IconAction(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: ButtonStyle = ButtonStyle.Borderless,
    enabled: Boolean = true,
) {
    IconButton(icon = { Icon(icon, contentDescription = null) }, onClick = onClick,
        contentDescription = contentDescription, modifier = modifier, style = style, enabled = enabled)
}
