package com.illixion.convolution.ui.pictures

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.StashQuery
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.button.ButtonStyle
import com.illixion.convolution.ui.components.IconAction
import metavrx.uiset.compose.theme.icons.Icons

/** All pictures on the Stash server. */
@Composable
fun PicturesRoute(app: AppContext) {
    val state by app.stash.stash.collectAsState()
    var term by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(state.server) { if (state.server != null) app.stash.show(StashQuery(term.trim())) }
    ScreenScaffold(stringResource(R.string.pictures_title), tag = "pictures-screen", actions = {
        if (state.server != null) {
            if (state.pictures.items.isNotEmpty()) IconAction(Icons.Regular.Play,
                onClick = { app.navigation.push(Page.Viewer(state.query, slideshow = true)) },
                contentDescription = stringResource(R.string.pictures_play_slideshow),
                modifier = Modifier.testTag("pictures-slideshow"), style = ButtonStyle.Secondary)
            StashSettingsAction(app)
        }
    }) {
        if (state.server == null) {
            ConnectStash(app)
        } else {
            Column(Modifier.fillMaxSize()) {
                SearchField(term, { term = it }, { app.stash.show(StashQuery(it.trim())) },
                    stringResource(R.string.pictures_search),
                    Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp))
                // Until the repository has left an album, it still holds another list.
                if (state.query.albumId == null) PictureGrid(app, state)
            }
        }
    }
}

@Composable
internal fun StashSettingsAction(app: AppContext) {
    IconAction(Icons.Regular.Settings, onClick = { app.navigation.push(Page.StashSetup) },
        contentDescription = stringResource(R.string.pictures_stash_settings),
        modifier = Modifier.testTag("pictures-stash-settings"), style = ButtonStyle.Secondary)
}

@Composable
internal fun ConnectStash(app: AppContext) {
    EmptyState(stringResource(R.string.pictures_connect_title), Modifier.fillMaxSize(),
        message = stringResource(R.string.pictures_connect_message), icon = Icons.Regular.Image,
        actionLabel = stringResource(R.string.pictures_connect_button),
        onAction = { app.navigation.push(Page.StashSetup) })
}
