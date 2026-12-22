package com.illixion.convolution

import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.lifecycle.lifecycleScope
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.LibraryViewModel
import com.illixion.convolution.data.platform.AppGraph
import com.illixion.convolution.ui.components.PosterCache
import com.illixion.convolution.ui.components.SignedImages
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.PlayChoice
import com.illixion.convolution.ui.shell.AppShell
import com.illixion.convolution.ui.shell.migrateLegacyStash
import com.illixion.convolution.ui.shell.LaunchFixture
import com.illixion.convolution.ui.shell.PlayLauncher
import com.illixion.convolution.ui.shell.SessionPlayerActions
import com.illixion.convolution.ui.shell.rememberShellNavigation
import com.illixion.convolution.ui.theme.ConvolutionTheme
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import metavrx.layout.compose.LocalSpatialSupported
import metavrx.layout.compose.SpatialScene
import org.json.JSONObject

/** The app's window: the theme and the shell. Screens live under ui/. */
class MainActivity : ComponentActivity() {
    private val library: LibraryViewModel by viewModels { LibraryViewModel.Factory(AppGraph.library(this)) }
    private val stash by lazy { AppGraph.stash(this) }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        AppGraph.onAccountGone = { PosterCache.evictAll(); SignedImages.evictAll() }
        val developer = readDeveloperFixture()
        val fixture = developer?.let {
            LaunchFixture(it.optString("subtitleLanguage"), it.optString("presentation"), it.optBoolean("startOver"))
        }
        if (developer != null) signInFixture(developer) else library.start()
        migrateLegacyStash(this)
        stash.refresh()
        setContent {
            SpatialScene(theme = { content -> ConvolutionTheme(content) }) {
                val layoutSupported = LocalSpatialSupported.current
                LaunchedEffect(layoutSupported) { Log.i("ConvolutionLayout", "spatial_windows_supported=$layoutSupported") }
                val navigation = rememberShellNavigation()
                val launcher = remember { PlayLauncher(this@MainActivity, library, fixture) }
                val app = remember(navigation, launcher) {
                    object : AppContext {
                        override val library = this@MainActivity.library
                        override val stash = this@MainActivity.stash
                        override val navigation = navigation
                        override val playback = SessionPlayerActions(launcher::showPlayer, launcher::showSpatialPlayer)
                        override fun play(item: LibraryItem, choice: PlayChoice) = launcher.play(item, choice)
                    }
                }
                AppShell(app, launcher)
            }
        }
    }

    override fun onResume() {
        super.onResume()
        library.refreshDownloads()
    }

    /** Debug builds: files/dev-launch.json names a server, an account and a title; read once. */
    private fun readDeveloperFixture(): JSONObject? {
        if (!BuildConfig.DEBUG) return null
        val file = java.io.File(filesDir, "dev-launch.json")
        if (!file.exists()) return null
        return try {
            JSONObject(file.readText())
        } catch (_: Exception) {
            Log.w("Convolution", "invalid_developer_fixture")
            null
        } finally {
            file.delete()
        }
    }

    private fun signInFixture(developer: JSONObject) {
        library.signIn(developer.getString("server"), developer.getString("username"), developer.getString("password"),
            remember = false)
        val name = developer.optString("playName")
        if (name.isNotEmpty()) lifecycleScope.launch {
            library.auth.first { it is AuthState.SignedIn }
            library.playByName(name, developer.optBoolean("startOver"))
        }
    }
}
