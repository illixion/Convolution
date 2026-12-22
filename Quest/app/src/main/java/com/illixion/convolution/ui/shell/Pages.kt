package com.illixion.convolution.ui.shell

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Destination
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.library.browse.BrowseRoute
import com.illixion.convolution.ui.library.detail.CollectionRoute
import com.illixion.convolution.ui.library.detail.DetailRoute
import com.illixion.convolution.ui.library.detail.SeriesRoute
import com.illixion.convolution.ui.library.home.LibraryHomeRoute
import com.illixion.convolution.ui.nowplaying.NowPlayingRoute
import com.illixion.convolution.ui.ondevice.OnDeviceRoute
import com.illixion.convolution.ui.pictures.AlbumPicturesRoute
import com.illixion.convolution.ui.pictures.AlbumsRoute
import com.illixion.convolution.ui.pictures.PicturesRoute
import com.illixion.convolution.ui.settings.SettingsRoute
import com.illixion.convolution.ui.settings.SettingsSectionRoute
import com.illixion.convolution.ui.settings.StashSetupRoute
import com.illixion.convolution.ui.signin.DeviceSetupRoute
import com.illixion.convolution.ui.signin.SignInRoute
import com.illixion.convolution.ui.viewer.ViewerRoute

/** Which owner's Route draws a page. */
@Composable
fun PageContent(app: AppContext, page: Page) {
    when (page) {
        is Page.Root -> RootContent(app, page.destination)
        is Page.Browse -> BrowseRoute(app, page.section)
        is Page.Detail -> DetailRoute(app, page.itemId)
        is Page.Series -> SeriesRoute(app, page.seriesId)
        is Page.Collection -> CollectionRoute(app, page.collectionId)
        is Page.AlbumPictures -> AlbumPicturesRoute(app, page.albumId, page.title)
        is Page.Viewer -> ViewerRoute(app, page)
        is Page.SettingsSection -> SettingsSectionRoute(app, page.section)
        Page.StashSetup -> StashSetupRoute(app)
        Page.DeviceSetup -> DeviceSetupRoute(app)
        Page.ComponentGallery -> ComponentGalleryRoute(app)
    }
}

@Composable
private fun RootContent(app: AppContext, destination: Destination) {
    when (destination) {
        Destination.Pictures -> PicturesRoute(app)
        // No source offers videos yet; the rail leaves the destination out.
        Destination.Videos -> Unit
        Destination.Albums -> AlbumsRoute(app)
        Destination.Library -> {
            val auth by app.library.auth.collectAsState()
            if (auth is AuthState.SignedIn || auth is AuthState.Unreachable) LibraryHomeRoute(app)
            else SignInRoute(app)
        }
        Destination.NowPlaying -> NowPlayingRoute(app)
        Destination.OnDevice -> OnDeviceRoute(app)
        Destination.Settings -> SettingsRoute(app)
    }
}
