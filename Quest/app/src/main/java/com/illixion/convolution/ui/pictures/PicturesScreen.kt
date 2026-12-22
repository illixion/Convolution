package com.illixion.convolution.ui.pictures

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.PhotoDepth
import com.illixion.convolution.R
import com.illixion.convolution.data.CoreError
import com.illixion.convolution.data.GridLayout
import com.illixion.convolution.data.StashPaged
import com.illixion.convolution.data.StashPicture
import com.illixion.convolution.data.StashQuery
import com.illixion.convolution.data.StashSort
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import com.illixion.convolution.ui.components.EmptyState
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.ScreenScaffold
import com.illixion.convolution.ui.components.SearchField
import com.illixion.convolution.ui.components.SignedServer
import com.illixion.convolution.ui.components.Skeleton
import com.illixion.convolution.ui.components.WindowStereo
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import com.illixion.convolution.ui.theme.panelColors
import kotlinx.collections.immutable.toPersistentList
import metavrx.uiset.compose.Icon
import metavrx.uiset.compose.Surface
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton
import metavrx.uiset.compose.dropdown.DropdownItem
import metavrx.uiset.compose.dropdown.IconDropdown
import metavrx.uiset.compose.theme.icons.Icons

/** What a picture grid shows: all pictures, or one album's. */
data class PicturesUi(
    /** A Stash server is set up. */
    val configured: Boolean,
    /** Null while the repository still holds another list than this page's. */
    val list: StashPaged<StashPicture>?,
    val server: SignedServer?,
    /** The search box's text, and what was last searched for. */
    val term: String,
    val searched: String,
    /** Set on an album's page. */
    val albumTitle: String?,
    val sort: SortChoice,
    val layout: GridLayout,
    val thumbnailTitles: Boolean,
)

/** What can be done on a picture grid. */
class PicturesActions(
    val onTerm: (String) -> Unit,
    val onSearch: (String) -> Unit,
    val onSort: (SortChoice) -> Unit,
    val onLayout: (GridLayout) -> Unit,
    /** The viewer on this list, from a picture. */
    val onOpen: (StashPicture) -> Unit,
    /** A slideshow of this list, from a picture or the start. */
    val onSlideshow: (StashPicture?) -> Unit,
    val onView3d: (StashPicture) -> Unit,
    val onLoadMore: () -> Unit,
    val onStashSetup: () -> Unit,
    /** Leaves the album for all pictures. */
    val onCloseAlbum: () -> Unit,
    /** Null on the destination's root. */
    val onBack: (() -> Unit)?,
)

/** All pictures on the Stash server. */
@Composable
fun PicturesRoute(app: AppContext) = PictureListRoute(app, album = null)

@Composable
internal fun PictureListRoute(app: AppContext, album: Page.AlbumPictures?) {
    val stash by app.stash.stash.collectAsState()
    val settings by app.library.settings.collectAsState()
    var term by rememberSaveable { mutableStateOf("") }
    var searched by rememberSaveable { mutableStateOf("") }
    val query = StashQuery(searched, album?.albumId, settings.stashSort, settings.stashSortDescending)
    LaunchedEffect(stash.server, query) { if (stash.server != null) app.stash.show(query) }

    fun view(picture: StashPicture?, slideshow: Boolean = false, ai3d: Boolean = false) =
        app.navigation.push(Page.Viewer(query, picture?.id, slideshow, ai3d))

    PicturesScreen(
        PicturesUi(
            configured = stash.server != null,
            list = stash.pictures.takeIf { stash.query == query },
            server = stash.server?.let { SignedServer(it, app.stash.header) },
            term = term, searched = searched, albumTitle = album?.title,
            sort = SortChoice(settings.stashSort, settings.stashSortDescending),
            layout = settings.gridLayout, thumbnailTitles = settings.thumbnailTitles,
        ),
        PicturesActions(
            onTerm = { term = it },
            onSearch = { searched = it.trim() },
            onSort = { choice ->
                app.library.updateSettings {
                    copy(stashSort = choice.sort, stashSortDescending = choice.descending)
                }
            },
            onLayout = { app.library.updateSettings { copy(gridLayout = it) } },
            onOpen = { view(it) },
            onSlideshow = { view(it, slideshow = true) },
            onView3d = { view(it, ai3d = true) },
            onLoadMore = app.stash::loadMorePictures,
            onStashSetup = { app.navigation.push(Page.StashSetup) },
            onCloseAlbum = {
                app.navigation.back()
                app.navigation.popToRoot(Destination.Pictures)
                app.navigation.select(Destination.Pictures)
            },
            onBack = if (album != null) ({ app.navigation.back() }) else null,
        ),
        // A different list starts at its top; coming back to one keeps its place.
        listKey = query,
    )
}

@Composable
fun PicturesScreen(state: PicturesUi, actions: PicturesActions, modifier: Modifier = Modifier, listKey: Any = Unit) {
    var menu by remember { mutableStateOf<StashPicture?>(null) }
    BoxWithConstraints(modifier.fillMaxSize()) {
        val searchWidth = searchFieldWidth(maxWidth.value).dp
        ScreenScaffold(stringResource(R.string.pictures_title),
            tag = if (state.albumTitle != null) "album-screen" else "pictures-screen", onBack = actions.onBack,
            actions = {
                if (!state.configured) return@ScreenScaffold
                SearchField(state.term, actions.onTerm, actions.onSearch, stringResource(R.string.pictures_search),
                    Modifier.width(searchWidth))
                SortMenu(state.sort, actions.onSort)
                val original = state.layout == GridLayout.Original
                IconAction(if (original) Icons.Regular.Apps else Icons.Regular.Image,
                    onClick = { actions.onLayout(if (original) GridLayout.Square else GridLayout.Original) },
                    contentDescription = stringResource(
                        if (original) R.string.pictures_layout_square else R.string.pictures_layout_original),
                    modifier = Modifier.testTag("pictures-layout"), style = ButtonStyle.Secondary)
                if (state.list?.items?.isNotEmpty() == true) IconAction(Icons.Regular.Play,
                    onClick = { actions.onSlideshow(null) },
                    contentDescription = stringResource(R.string.pictures_play_slideshow),
                    modifier = Modifier.testTag("pictures-slideshow"), style = ButtonStyle.Secondary)
            }) {
            Column(Modifier.fillMaxSize()) {
                state.albumTitle?.takeIf { state.configured }?.let { AlbumBanner(it, actions.onCloseAlbum) }
                val list = state.list
                when {
                    !state.configured -> ConnectStash(actions.onStashSetup)
                    list == null -> Unit
                    list.items.isNotEmpty() -> key(listKey) {
                        PictureGrid(list, state.server, state.layout, state.thumbnailTitles,
                            onOpen = actions.onOpen, onMenu = { menu = it }, onLoadMore = actions.onLoadMore)
                    }
                    list.error != null -> LoadError(list.error, actions.onLoadMore, actions.onStashSetup)
                    !list.loaded -> GridSkeleton()
                    state.searched.isNotEmpty() -> EmptyState(
                        stringResource(R.string.pictures_no_match, state.searched),
                        Modifier.testTag("pictures-empty"), icon = Icons.Regular.Search,
                        actionLabel = stringResource(R.string.pictures_clear),
                        onAction = { actions.onTerm(""); actions.onSearch("") })
                    else -> EmptyState(
                        stringResource(if (state.albumTitle != null) R.string.pictures_album_empty
                            else R.string.pictures_none),
                        Modifier.testTag("pictures-empty"), icon = Icons.Regular.Image)
                }
            }
        }
    }
    menu?.let { picture ->
        PictureMenu(picture, onDismiss = { menu = null }, onOpen = actions.onOpen,
            onSlideshow = actions.onSlideshow, onView3d = actions.onView3d)
    }
}

@Composable
private fun SortMenu(selected: SortChoice, onSort: (SortChoice) -> Unit) {
    val items = SORT_CHOICES.mapIndexed { index, choice ->
        DropdownItem(stringResource(sortName(choice.sort)), index.toString(),
            stringResource(directionName(choice)))
    }.toPersistentList()
    IconDropdown(
        icon = { Icon(Icons.Regular.ListSort, contentDescription = stringResource(R.string.pictures_sort)) },
        items = items, onItemSelected = { onSort(SORT_CHOICES[it.key.toInt()]) },
        modifier = Modifier.testTag("pictures-sort"),
        selectedItem = items.getOrNull(SORT_CHOICES.indexOf(selected)))
}

private fun sortName(sort: StashSort): Int = when (sort) {
    StashSort.Added -> R.string.pictures_sort_added
    StashSort.Date -> R.string.pictures_sort_date
    StashSort.Title -> R.string.pictures_sort_title
    StashSort.Rating -> R.string.pictures_sort_rating
    StashSort.Size -> R.string.pictures_sort_size
    StashSort.Random -> R.string.pictures_sort_random
}

private fun directionName(choice: SortChoice): Int = when (choice.sort) {
    StashSort.Title -> if (choice.descending) R.string.pictures_order_za else R.string.pictures_order_az
    StashSort.Rating -> if (choice.descending) R.string.pictures_order_highest else R.string.pictures_order_lowest
    StashSort.Size -> if (choice.descending) R.string.pictures_order_largest else R.string.pictures_order_smallest
    else -> if (choice.descending) R.string.pictures_order_newest else R.string.pictures_order_oldest
}

/** The album the grid is filtered to; closing it shows all pictures. */
@Composable
private fun AlbumBanner(title: String, onClose: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter, vertical = 4.dp)) {
        Surface(Modifier.testTag("pictures-album-banner"), colors = panelColors(),
            shape = RoundedCornerShape(24.dp), onClick = onClose) {
            Row(Modifier.heightIn(min = Layout.minTarget).padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Regular.Folder, contentDescription = null, modifier = Modifier.size(20.dp))
                Text(stringResource(R.string.pictures_album_banner, title), maxLines = 1,
                    overflow = TextOverflow.Ellipsis)
                Icon(Icons.Regular.Close, contentDescription = stringResource(R.string.pictures_close_album),
                    modifier = Modifier.size(20.dp))
            }
        }
    }
}

/** What a long press on a picture offers. */
@Composable
private fun PictureMenu(
    picture: StashPicture,
    onDismiss: () -> Unit,
    onOpen: (StashPicture) -> Unit,
    onSlideshow: (StashPicture?) -> Unit,
    onView3d: (StashPicture) -> Unit,
) {
    val context = LocalContext.current
    val supported = remember { WindowStereo.supported() }
    val installed = remember { PhotoDepth.installed(context) }
    ChoiceDialog(
        picture.title.ifBlank { stringResource(R.string.pictures_picture) },
        listOf(
            Choice("open", stringResource(R.string.pictures_open_picture)),
            Choice("slideshow", stringResource(R.string.pictures_slideshow_from_here)),
            Choice("ai3d", stringResource(R.string.pictures_view_ai3d), subtitle = when {
                !supported -> stringResource(R.string.pictures_ai3d_unsupported)
                !installed -> stringResource(R.string.pictures_ai3d_needs_model)
                else -> null
            }, enabled = supported),
        ),
        selected = null,
        onSelect = { key ->
            onDismiss()
            when (key) {
                "open" -> onOpen(picture)
                "slideshow" -> onSlideshow(picture)
                else -> onView3d(picture)
            }
        },
        onDismiss = onDismiss)
}

/** The server could not be read: say which way, and what can be done. */
@Composable
internal fun LoadError(error: CoreError, onRetry: () -> Unit, onStashSetup: () -> Unit) {
    val failure = loadFailure(error)
    val title = stringResource(when (failure) {
        LoadFailure.Unreachable -> R.string.pictures_unreachable_title
        LoadFailure.Refused -> R.string.pictures_refused_title
        LoadFailure.Other -> R.string.pictures_error_title
    })
    val message = when (failure) {
        LoadFailure.Unreachable -> stringResource(R.string.pictures_unreachable_message)
        LoadFailure.Refused -> stringResource(R.string.pictures_refused_message)
        LoadFailure.Other -> stringResource(R.string.pictures_error_message, error.code)
    }
    val refused = failure == LoadFailure.Refused
    Column(Modifier.fillMaxWidth().testTag("pictures-error"), horizontalAlignment = Alignment.CenterHorizontally) {
        EmptyState(title, message = message, icon = Icons.Regular.Error,
            actionLabel = stringResource(if (refused) R.string.pictures_stash_settings else R.string.common_try_again),
            onAction = if (refused) onStashSetup else onRetry)
        LabelButton(label = stringResource(if (refused) R.string.common_try_again else R.string.pictures_stash_settings),
            style = ButtonStyle.Secondary, onClick = if (refused) onRetry else onStashSetup)
    }
}

/** Placeholders for the first page. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GridSkeleton() {
    FlowRow(Modifier.fillMaxSize().padding(horizontal = Layout.gutter, vertical = 8.dp).testTag("pictures-loading"),
        horizontalArrangement = Arrangement.spacedBy(Layout.cardGap),
        verticalArrangement = Arrangement.spacedBy(Layout.cardGap)) {
        repeat(12) { Skeleton(Modifier.size(150.dp)) }
    }
}

@Composable
internal fun ConnectStash(onConnect: () -> Unit) {
    EmptyState(stringResource(R.string.pictures_connect_title), Modifier.fillMaxSize(),
        message = stringResource(R.string.pictures_connect_message), icon = Icons.Regular.Image,
        actionLabel = stringResource(R.string.pictures_connect_button), onAction = onConnect)
}
