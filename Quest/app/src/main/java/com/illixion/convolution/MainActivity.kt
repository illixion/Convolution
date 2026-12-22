package com.illixion.convolution

import androidx.compose.ui.res.stringResource
import android.content.Intent
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import androidx.lifecycle.lifecycleScope
import com.illixion.convolution.data.*
import com.illixion.convolution.data.platform.AppGraph
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.json.JSONObject
import metavrx.layout.compose.SpatialScene
import metavrx.layout.compose.LocalSpatialSupported
import metavrx.layout.window.compose.SpatialWindow
import metavrx.layout.window.compose.layout.WindowModifier
import metavrx.layout.window.compose.layout.size
import metavrx.layout.window.compose.state.WindowFallback
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

private enum class MainTab(val label: Int) {
    Pictures(R.string.pictures), Albums(R.string.albums), Library(R.string.library)
}

class MainActivity : ComponentActivity() {
    private val library: LibraryViewModel by viewModels { LibraryViewModel.Factory(AppGraph.library(this)) }
    private var fixture: JSONObject? = null
    private var fixtureError by mutableStateOf("")
    private val setupStore by lazy { SetupStore(this) }
    private var stashRevision by mutableIntStateOf(0)

    @OptIn(ExperimentalComposeUiApi::class)
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        AppGraph.onAccountGone = { PosterCache.evictAll() }
        if (BuildConfig.DEBUG) {
            val file = java.io.File(filesDir, "dev-launch.json")
            if (file.exists()) {
                try { fixture = JSONObject(file.readText()) } catch (_: Exception) { fixtureError = "Invalid developer fixture" }
                file.delete()
            }
        }
        val developer = fixture
        if (developer != null) signInFixture(developer) else library.start()
        setContent {
            var settingsOpen by remember { mutableStateOf(false) }
            var receivingSetup by remember { mutableStateOf(false) }
            val openSetup = { receivingSetup = true; settingsOpen = true }
            var mainTab by rememberSaveable { mutableStateOf(MainTab.Library) }
            val auth by library.auth.collectAsState()
            val catalog by library.library.collectAsState()
            val downloads by library.downloads.collectAsState()
            val notice by library.notice.collectAsState()
            val requested by library.playRequest.collectAsState()
            var selectedId by rememberSaveable { mutableStateOf<String?>(null) }
            var picked by remember { mutableStateOf<LibraryItem?>(null) }
            var qualityTarget by remember { mutableStateOf<LibraryItem?>(null) }
            var choosingSubtitles by remember { mutableStateOf<PlaybackPlan?>(null) }
            var server by rememberSaveable { mutableStateOf(library.settings.value.server.ifEmpty { "http://127.0.0.1:8097" }) }
            var username by rememberSaveable { mutableStateOf("") }
            var password by remember { mutableStateOf("") }
            var offlineBrowsing by rememberSaveable { mutableStateOf(false) }
            val busy = auth is AuthState.Connecting || catalog.preparingItemId != null
            val selected = selectedId?.let { catalog.find(it) ?: picked?.takeIf { item -> item.id == it } }
            val status = fixtureError.ifEmpty { notice?.let { describe(it) }.orEmpty() }

            LaunchedEffect(requested) {
                val plan = requested ?: return@LaunchedEffect
                library.playRequestHandled()
                val autoLanguage = fixture?.optString("subtitleLanguage")
                when {
                    autoLanguage != null -> open(plan, plan.subtitles.firstOrNull {
                        it.playable && it.language == autoLanguage }?.index ?: -1)
                    plan.json.containsKey("burnSubtitleIndex") -> open(plan, -1)
                    plan.selectableSubtitles.isNotEmpty() -> choosingSubtitles = plan
                    else -> open(plan, -1)
                }
            }

            SpatialScene(theme = { content -> ConvolutionTheme(content) }) {
                val layoutSupported = LocalSpatialSupported.current
                LaunchedEffect(layoutSupported) { Log.i("ConvolutionLayout", "spatial_windows_supported=$layoutSupported") }
                Column(Modifier.fillMaxSize().semantics { testTagsAsResourceId = BuildConfig.DEBUG }) {
                    Box(Modifier.fillMaxWidth().weight(1f)) {
                        val browser = @Composable { offline: Boolean ->
                            LibraryBrowser(
                                library = library, state = catalog, downloads = downloads, selected = selected,
                                status = status, busy = busy, offline = offline,
                                onSelect = { picked = it; selectedId = it.id }, onBack = { selectedId = null },
                                onPlay = { item, quality ->
                                    when (quality) {
                                        "choose" -> qualityTarget = item
                                        "preferred" -> library.play(item, startOver = fixture?.optBoolean("startOver") == true)
                                        else -> library.play(item, StreamQuality.of(quality))
                                    }
                                },
                                onOpenPlayer = ::openExisting,
                            )
                        }
                        if (mainTab != MainTab.Library) {
                            key(stashRevision) {
                                StashPictures(
                                    albums = mainTab == MainTab.Albums,
                                    onSetup = openSetup,
                                    modifier = Modifier.fillMaxSize(),
                                )
                            }
                        } else when (val account = auth) {
                            is AuthState.SignedIn -> browser(false)
                            is AuthState.Unreachable -> Column(Modifier.fillMaxSize()) {
                                Row(Modifier.fillMaxWidth().padding(horizontal = 30.dp, vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Text(stringResource(R.string.server_unreachable, account.account.server), Modifier.weight(1f))
                                    LabelButton(label = stringResource(R.string.try_again), onClick = library::reconnect)
                                }
                                Box(Modifier.weight(1f)) { browser(true) }
                            }
                            else -> if (offlineBrowsing && downloads.isNotEmpty()) Column(Modifier.fillMaxSize()) {
                                LabelButton(label = stringResource(R.string.sign_in), style = ButtonStyle.Secondary,
                                    modifier = Modifier.padding(start = 30.dp, top = 12.dp),
                                    onClick = { offlineBrowsing = false })
                                Box(Modifier.weight(1f)) { browser(true) }
                            } else {
                                SignInPanel(server, { server = it }, username, { username = it }, password, { password = it },
                                    busy, status, onSetup = openSetup) {
                                    val secret = password
                                    password = ""
                                    library.signIn(server, username, secret, remember = fixture == null)
                                }
                                Row(Modifier.align(Alignment.BottomEnd).padding(20.dp),
                                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    if (downloads.isNotEmpty()) LabelButton(label = stringResource(R.string.downloads),
                                        style = ButtonStyle.Secondary, onClick = { offlineBrowsing = true })
                                    if (!busy && library.hasSavedAccount()) {
                                        LabelButton(label = stringResource(R.string.reconnect_saved_jellyfin_account),
                                            onClick = library::reconnect)
                                    }
                                }
                            }
                        }
                    }
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                    ) {
                        MainTab.entries.forEach { tab ->
                            LabelButton(label = stringResource(tab.label), onClick = { mainTab = tab },
                                modifier = Modifier.semantics { this.selected = mainTab == tab },
                                style = if (tab == mainTab) ButtonStyle.Primary else ButtonStyle.Secondary)
                        }
                        LabelButton(label = stringResource(R.string.settings), onClick = { settingsOpen = true }, style = ButtonStyle.Secondary)
                    }
                }
                if (settingsOpen) SpatialWindow(
                    key = "convolution-settings",
                    modifier = WindowModifier.size(480.dp, 720.dp),
                    fallbackStrategy = WindowFallback.Inline,
                ) {
                    if (receivingSetup) {
                        DeviceSetupPanel(lifecycle = lifecycle, onImport = ::importDeviceSetup, onClose = { receivingSetup = false })
                    } else {
                        SpatialSettingsPanel(
                            titleCount = catalog.catalog(Catalog.Movies).total,
                            onClose = { settingsOpen = false },
                            onSignOut = if (auth is AuthState.SignedOut && !library.hasSavedAccount()) null else {
                                { selectedId = null; library.signOut(); settingsOpen = false }
                            },
                            onSetup = { receivingSetup = true },
                            setupEnabled = !busy,
                        )
                    }
                }
                choosingSubtitles?.let { plan ->
                    val preferred = preferredSubtitle(plan.subtitles, library.settings.value.subtitleLanguage)
                    val choose = { index: Int ->
                        choosingSubtitles = null
                        val track = plan.subtitles.firstOrNull { it.index == index }
                        if (track?.burnIn == true) {
                            // A picture track needs a stream with it drawn in.
                            library.play(catalog.find(plan.itemId) ?: LibraryItem(plan.itemId, plan.title, ItemType.Other),
                                subtitleIndex = index)
                        } else open(plan, index)
                    }
                    AlertDialog(onDismissRequest = { choosingSubtitles = null },
                        title = { Text(stringResource(R.string.subtitles)) },
                        text = { Column {
                            TextButton(onClick = { choose(-1) }) { Text(stringResource(R.string.off)) }
                            plan.selectableSubtitles.forEach { track ->
                                val name = if (track.burnIn) stringResource(R.string.converted_subtitle, track.name) else track.name
                                TextButton(onClick = { choose(track.index) }) {
                                    Text(if (track == preferred) stringResource(R.string.preferred_subtitle, name) else name)
                                }
                            }
                        } },
                        confirmButton = {},
                        dismissButton = { TextButton(onClick = { choosingSubtitles = null }) { Text(stringResource(R.string.cancel)) } })
                }
                qualityTarget?.let { item -> AlertDialog(
                    onDismissRequest = { qualityTarget = null }, title = { Text(stringResource(R.string.playback_quality)) },
                    text = { Column {
                        listOf(stringResource(R.string.auto) to StreamQuality.Auto,
                            stringResource(R.string.always_direct_play) to StreamQuality.Original,
                            "4K · 40 Mbps" to StreamQuality.Mbps40, "1440p · 30 Mbps" to StreamQuality.Mbps30,
                            "1080p · 20 Mbps" to StreamQuality.Mbps20, "1080p · 10 Mbps" to StreamQuality.Mbps10,
                            "720p · 4 Mbps" to StreamQuality.Mbps4, "480p · 1.5 Mbps" to StreamQuality.Mbps1_5,
                        ).forEach { (label, quality) ->
                            TextButton(onClick = { qualityTarget = null; library.play(item, quality) }) { Text(label) }
                        }
                    } }, confirmButton = {},
                    dismissButton = { TextButton(onClick = { qualityTarget = null }) { Text(stringResource(R.string.cancel)) } }
                ) }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        library.refreshDownloads()
    }

    /** Debug builds: signs in from files/dev-launch.json and plays the title it names. */
    private fun signInFixture(developer: JSONObject) {
        library.signIn(developer.getString("server"), developer.getString("username"), developer.getString("password"),
            remember = false)
        val name = developer.optString("playName")
        if (name.isNotEmpty()) lifecycleScope.launch {
            library.auth.first { it is AuthState.SignedIn }
            library.playByName(name, developer.optBoolean("startOver"))
        }
    }

    @Composable
    private fun describe(notice: Notice): String = when (notice) {
        Notice.Connected -> stringResource(R.string.choose_a_title)
        Notice.LibraryUpdated -> stringResource(R.string.library_updated)
        is Notice.Preparing -> stringResource(
            if (notice.action == Action.Download) R.string.preparing_offline_download else R.string.preparing_playback)
        Notice.DownloadQueued -> stringResource(R.string.download_queued_android_will_notify_you_when_it_is_ready)
        Notice.DownloadRemoved -> stringResource(R.string.offline_download_removed)
        is Notice.Failed -> when {
            notice.error.code == "not_signed_in" -> stringResource(R.string.sign_in_first)
            notice.action == Action.SignIn -> stringResource(R.string.could_not_connect_to_jellyfin_check_the_server_and_sign_in)
            else -> notice.error.message
        }
    }

    private fun importDeviceSetup(payload: JSONObject): String {
        if (library.auth.value is AuthState.Connecting || library.library.value.preparingItemId != null) {
            return "Wait for Convolution to finish its current action, then send again."
        }
        val (hasStash, hasJellyfin) = setupStore.import(payload)
        if (hasStash) stashRevision++
        if (hasJellyfin) library.accountReplaced()
        return ""
    }

    private fun open(plan: PlaybackPlan, subtitleIndex: Int) {
        PlaybackSession.open(this, JSONObject(library.chooseSubtitle(plan, subtitleIndex)))
        val mode = fixture?.optString("presentation"); fixture = null
        val type = when (mode) {
            "spatial" -> SpatialPlayerActivity::class.java
            "native" -> PlayerActivity::class.java
            else -> HomePlayerActivity::class.java
        }
        val intent = Intent(this, type).setAction(Intent.ACTION_MAIN)
        if (type != HomePlayerActivity::class.java) intent.addCategory("com.oculus.intent.category.VR")
        startActivity(intent)
    }

    private fun openExisting() {
        startActivity(Intent(this, HomePlayerActivity::class.java).setAction(Intent.ACTION_MAIN))
    }
}
