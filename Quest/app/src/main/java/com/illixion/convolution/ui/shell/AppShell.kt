package com.illixion.convolution.ui.shell

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.R
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.ui.components.NavRail
import com.illixion.convolution.ui.components.RailEntry
import com.illixion.convolution.ui.components.RailItem
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.contracts.coversWindow
import com.illixion.convolution.ui.nowplaying.MiniPlayer
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.SurfaceColors
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The window: rail, the current page, the mini player, and Back. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun AppShell(app: AppContext, launcher: PlayLauncher) {
    val navigation = app.navigation
    val state = navigation.state
    val page = state.top.page
    val auth by app.library.auth.collectAsState()
    val requested by app.library.playRequest.collectAsState()

    LaunchedEffect(requested) { requested?.let(launcher::onPlan) }
    // A departed account's pages mean nothing to the next one.
    LaunchedEffect(auth is AuthState.SignedOut) {
        if (auth is AuthState.SignedOut) navigation.popToRoot(Destination.Library)
    }
    // Registered before the page, so a page's own BackHandler comes first. At a
    // destination's root nothing handles Back and the system leaves the app.
    BackHandler(enabled = state.canGoBack) { navigation.back() }

    val ui = UiSetTheme.colorScheme.background
    Surface(Modifier.fillMaxSize().semantics { testTagsAsResourceId = BuildConfig.DEBUG },
        colors = SurfaceColors(ui.container, ui.content), shape = RectangleShape) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val expanded = maxWidth >= 920.dp
            Row(Modifier.fillMaxSize()) {
                if (!page.coversWindow) ShellRail(app, expanded)
                Column(Modifier.weight(1f).fillMaxHeight()) {
                    Box(Modifier.weight(1f).fillMaxWidth()) {
                        PageHost(app)
                        NoticeBanner(app.library, Modifier.align(Alignment.BottomCenter))
                    }
                    if (!page.coversWindow && page != Page.Root(Destination.NowPlaying)) MiniPlayer(app)
                }
            }
        }
    }
    SubtitleQuestion(launcher, app.library)
}

/** The top page, with each page's scroll and fields kept while it is on a stack. */
@Composable
private fun PageHost(app: AppContext) {
    val state = app.navigation.state
    val holder = rememberSaveableStateHolder()
    var held by remember { mutableStateOf(emptySet<Long>()) }
    LaunchedEffect(state.ids) {
        (held - state.ids).forEach(holder::removeState)
        held = state.ids
    }
    val entry = state.top
    holder.SaveableStateProvider(entry.id) { PageContent(app, entry.page) }
}

@Composable
private fun ShellRail(app: AppContext, expanded: Boolean) {
    val navigation = app.navigation
    val state = navigation.state
    val playing by NowPlaying.state.collectAsState()
    val stash by app.stash.stash.collectAsState()

    fun item(destination: Destination, label: String, icon: androidx.compose.ui.graphics.vector.ImageVector,
             dot: Boolean = false) =
        RailItem(destination.name.lowercase(), label, icon, selected = state.current == destination, dot = dot)

    val items = listOf(
        item(Destination.Pictures, stringResource(R.string.shell_pictures), Icons.Regular.Image),
        item(Destination.Albums, stringResource(R.string.shell_albums), Icons.Regular.Folder),
        item(Destination.Library, stringResource(R.string.shell_library), Icons.Regular.Library),
        item(Destination.NowPlaying, stringResource(R.string.shell_now_playing), Icons.Regular.PlayCircle,
            dot = playing != null),
        item(Destination.OnDevice, stringResource(R.string.shell_on_device), Icons.Regular.Download),
    )
    val settings = item(Destination.Settings, stringResource(R.string.shell_settings), Icons.Regular.Settings)

    // A slideshow of what is being looked at, as on the Vision Pro.
    val page = state.top.page
    val albumShown = (page as? Page.AlbumPictures)?.albumId
    val slideshow = stash.server != null && stash.pictures.items.isNotEmpty() &&
        ((page == Page.Root(Destination.Pictures) && stash.query.albumId == null) ||
            (albumShown != null && stash.query.albumId == albumShown))
    val slideshowLabel = stringResource(R.string.shell_slideshow)

    NavRail(items, listOf(settings), expanded, onSelect = { key ->
        Destination.entries.firstOrNull { it.name.lowercase() == key }?.let(navigation::select)
    }) {
        if (slideshow) {
            HorizontalDivider(Modifier.padding(vertical = 8.dp), color = UiSetTheme.colorScheme.divider)
            RailEntry(RailItem("slideshow", slideshowLabel, Icons.Regular.Play), expanded) {
                navigation.push(Page.Viewer(stash.query, slideshow = true))
            }
        }
    }
}
