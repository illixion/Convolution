package com.illixion.convolution.ui.player

import android.content.Context
import android.util.Log
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.R
import com.illixion.convolution.data.Action
import com.illixion.convolution.data.AppSettings
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.NowPlaying
import com.illixion.convolution.data.Notice
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.data.PlaybackError
import com.illixion.convolution.data.PlaybackPlan
import com.illixion.convolution.data.PlayerMessage
import com.illixion.convolution.data.PlayerMessages
import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.QualityReason
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleSize
import com.illixion.convolution.data.TranscodingInfo
import com.illixion.convolution.data.platform.AppGraph
import com.illixion.convolution.ui.contracts.PlayerActions
import com.illixion.convolution.ui.shell.SessionPlayerActions
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/** The card that offers the next episode; [seconds] counts down while autoplay is on. */
data class UpNextCard(val item: LibraryItem, val seconds: Int?)

/** A skip on offer: its kind is the core's ("intro", "recap", "outro", "preview", "commercial"). */
data class SkipOffer(val kind: String)

/** Everything a player draws. A screen takes this and [PlayerCallbacks], nothing else. */
data class PlayerViewState(
    val title: String,
    val now: NowPlayingState?,
    val positionSeconds: Double,
    val durationSeconds: Double,
    val paused: Boolean,
    val speed: Float,
    val skip: SkipOffer?,
    val decoded: DecodedPicture?,
    val packing: Int,
    val info: MediaInfo?,
    val transcoding: TranscodingInfo?,
    val settings: AppSettings,
    /** Null when the server can't be told (offline, signed out, unknown title). */
    val watched: Boolean?,
    val panel: PlayerPanel?,
    val upNext: UpNextCard?,
    /** A previous or next step is possible: a chapter, or the next episode. */
    val hasNext: Boolean,
    val message: PlayerMessage?,
    /** When the person dismissed a step-down banner; the banner writes it. */
    val dismissedStep: MutableState<Long>,
    val debugStall: QualityEvent?,
) {
    val error: PlaybackError? get() = now?.error
    /** No frame yet, so there is nothing to show but that it is coming. */
    val opening: Boolean get() = error == null && decoded?.ready != true
    val buffering: Boolean get() = error == null && !opening && now?.buffering == true
    /** Quality changes, with the debug build's pretend stall among them. */
    val events: List<QualityEvent>
        get() = (now?.events.orEmpty() + listOfNotNull(debugStall)).sortedBy { it.atMillis }
}

/** What a player screen can ask for, beyond the playback commands. */
interface PlayerCallbacks {
    val playback: PlayerActions
    fun open(panel: PlayerPanel)
    fun closePanel()
    fun previous()
    fun next()
    fun setSubtitleSize(size: SubtitleSize)
    fun setWatched(watched: Boolean)
    fun playNext()
    fun cancelUpNext()
    fun dismissMessage(id: Long)
    /** "Back to original" on a step-down banner. */
    fun restoreQuality(quality: StreamQuality)
    /** Debug builds: show the step-down banner without a stall. */
    fun debugStall()
}

/**
 * The player screens' state, over one PlaybackSession: what both presentations
 * need that the session doesn't hold itself. The activity owns it for as long as
 * it shows that session.
 */
class PlayerController(
    context: Context,
    val session: PlaybackSession,
    private val scope: CoroutineScope,
    /** The session was replaced by the next episode's. */
    private val onSessionChanged: () -> Unit,
) : PlayerCallbacks {
    private val app = context.applicationContext
    private val library = AppGraph.library(app)
    override val playback: PlayerActions = SessionPlayerActions(show = { })

    var panel by mutableStateOf<PlayerPanel?>(null)
        private set
    private var decoded by mutableStateOf<DecodedPicture?>(null)
    private var transcoding by mutableStateOf<TranscodingInfo?>(null)
    private var nextEpisode by mutableStateOf<LibraryItem?>(null)
    private var dismissedNext by mutableStateOf<String?>(null)
    private var countdown by mutableStateOf<Int?>(null)
    private val dismissedStep = mutableStateOf(0L)
    private var fakeStall by mutableStateOf<QualityEvent?>(null)
    private var startingNext = false

    /** From PlaybackSession.Host: what the decoder reports. */
    fun picture(aspect: Float, layout: Int, ready: Boolean, width: Int, height: Int) {
        decoded = DecodedPicture(width, height, ready || decoded?.ready == true, layout, aspect)
    }

    override fun open(panel: PlayerPanel) { this.panel = panel }
    override fun closePanel() { panel = null }
    override fun dismissMessage(id: Long) = PlayerMessages.dismiss(id)

    override fun restoreQuality(quality: StreamQuality) {
        fakeStall = null
        playback.selectQuality(quality)
    }

    override fun debugStall() {
        if (!BuildConfig.DEBUG) return
        fakeStall = QualityEvent(StreamQuality.Original, StreamQuality.Mbps10, QualityReason.Stalled, applied = true,
            atMillis = android.os.SystemClock.elapsedRealtime())
    }

    override fun previous() {
        session.seekTo(previousTarget(session.position(), NowPlaying.state.value?.chapters.orEmpty()))
    }

    override fun next() {
        val target = nextChapterStart(session.position(), NowPlaying.state.value?.chapters.orEmpty())
        if (target != null) session.seekTo(target) else if (nextEpisode != null) playNext()
    }

    override fun setSubtitleSize(size: SubtitleSize) = library.updateSettings { copy(subtitleSize = size) }

    override fun setWatched(watched: Boolean) {
        val id = NowPlaying.state.value?.itemId ?: return
        library.library.value.find(id)?.let { library.setPlayed(it, watched) }
    }

    override fun cancelUpNext() {
        dismissedNext = nextEpisode?.id
        countdown = null
    }

    override fun playNext() {
        val next = nextEpisode ?: return
        if (startingNext) return
        startingNext = true
        countdown = null
        val now = NowPlaying.state.value
        scope.launch {
            PlayerPlans.expect(next.id)
            try {
                library.playRequestHandled()
                val before = library.notice.value
                library.play(next)
                // The plan, or the library saying it couldn't make one.
                val plan = withTimeoutOrNull(30_000) {
                    merge(
                        library.playRequest.filterNotNull().filter { it.itemId == next.id },
                        library.notice.filter { it !== before && it is Notice.Failed && it.action == Action.Playback }
                            .map { null },
                    ).first()
                }
                if (plan == null) {
                    PlayerMessages.post(R.string.player_next_failed)
                    return@launch
                }
                PlayerPlans.take(plan)
                library.playRequestHandled()
                val subtitle = now?.let { carriedSubtitle(it.subtitles, it.subtitleIndex, plan.subtitles) } ?: -1
                PlaybackSession.open(app, JSONObject(plan.sessionJson(subtitle)))
                onSessionChanged()
            } catch (e: Exception) {
                Log.w("ConvolutionPlayer", "up_next_failed")
                PlayerMessages.post(R.string.player_next_failed)
            } finally {
                PlayerPlans.release()
                startingNext = false
            }
        }
    }

    /** The episode after the one playing: in its season, else the next season's first. */
    private suspend fun findNext(item: LibraryItem): LibraryItem? {
        if (item.type != ItemType.Episode || item.seriesId.isEmpty()) return null
        library.openSeries(item)
        suspend fun loaded() = withTimeoutOrNull(15_000) {
            library.library.map { it.series[item.seriesId] }
                .first { it != null && !it.loadingSeasons && (it.episodes.loaded || it.episodes.error != null) }
        }
        var series = loaded() ?: return null
        if (item.seasonId.isNotEmpty() && series.selectedSeasonId != item.seasonId) {
            library.selectSeason(item.seriesId, item.seasonId)
            series = loaded() ?: return null
        }
        episodeAfter(item, series.episodes.items)?.let { return it }
        if (series.episodes.items.lastOrNull()?.id != item.id) return null
        if (series.episodes.canLoadMore) {
            val count = series.episodes.items.size
            library.loadMoreEpisodes(item.seriesId)
            val more = withTimeoutOrNull(15_000) {
                library.library.map { it.series[item.seriesId]?.episodes }
                    .first { it != null && it.items.size > count }
            } ?: return null
            return episodeAfter(item, more.items)
        }
        val season = series.seasons.filter { it.seasonNumber > item.seasonNumber }.minByOrNull { it.seasonNumber }
            ?: return null
        library.selectSeason(item.seriesId, season.id)
        return loaded()?.takeIf { it.selectedSeasonId == season.id }?.episodes?.items?.firstOrNull()
    }

    /** The state to draw, kept current. */
    @Composable
    fun state(): PlayerViewState {
        val playing by NowPlaying.state.collectAsState()
        val message by PlayerMessages.state.collectAsState()
        val stored by library.settings.collectAsState()
        val shelves by library.library.collectAsState()
        val auth by library.auth.collectAsState()

        var position by remember { mutableStateOf(session.position()) }
        var duration by remember { mutableStateOf(session.duration()) }
        var paused by remember { mutableStateOf(session.paused()) }
        var speed by remember { mutableStateOf(session.speed()) }
        var skip by remember { mutableStateOf<SkipOffer?>(null) }
        LaunchedEffect(session) {
            while (true) {
                position = session.position()
                duration = session.duration()
                paused = session.paused()
                speed = session.speed()
                skip = session.skipSuggestion()?.let { SkipOffer(it.optString("kind")) }
                delay(200)
            }
        }

        val now = playing
        val itemId = now?.itemId.orEmpty()
        val signedIn = auth is AuthState.SignedIn
        val offline = now?.offline == true
        // The file's facts and the current Watched state.
        LaunchedEffect(itemId, signedIn) {
            if (itemId.isNotEmpty() && signedIn && !offline) library.openDetail(itemId)
        }
        val info = shelves.details[itemId]?.info
        val item = shelves.find(itemId)

        val method = now?.stream?.method
        LaunchedEffect(panel, method, itemId) {
            transcoding = null
            while (panel == PlayerPanel.Info && method != null && method != StreamMethod.DirectPlay && !offline) {
                transcoding = library.transcodingInfo()
                delay(3000)
            }
        }

        LaunchedEffect(itemId, item?.type, signedIn) {
            nextEpisode = null
            countdown = null
            val current = item ?: return@LaunchedEffect
            if (signedIn && !offline) nextEpisode = findNext(current)
        }
        val offered = nextEpisode != null && now?.error == null && dismissedNext != nextEpisode?.id
        val ended = atEnd(position, duration) && paused
        // A short episode with no marked credits has no "last seconds"; the end itself still offers it.
        val due = offered && (ended || upNextDue(skip?.kind, position, duration))
        // Credits count down only where they are marked: without marks nothing is cut short.
        val counting = due && stored.playNextEpisode && !paused && skip?.kind == "outro"
        LaunchedEffect(counting) {
            if (!counting) {
                countdown = null
                return@LaunchedEffect
            }
            var left = UP_NEXT_COUNTDOWN_SECONDS
            while (left > 0) {
                countdown = left
                delay(1000)
                left--
            }
            playNext()
        }
        LaunchedEffect(ended, offered) {
            if (ended && offered && stored.playNextEpisode) playNext()
        }

        val chapters = now?.chapters.orEmpty()
        return PlayerViewState(
            title = now?.title ?: session.title(),
            now = now,
            positionSeconds = position,
            durationSeconds = duration,
            paused = paused,
            speed = speed,
            skip = skip,
            decoded = decoded,
            packing = decoded?.packing ?: session.packing(),
            info = info,
            transcoding = transcoding,
            settings = stored,
            watched = if (signedIn && !offline) item?.played else null,
            panel = panel,
            upNext = nextEpisode?.takeIf { due }?.let { UpNextCard(it, countdown) },
            hasNext = nextEpisode != null || nextChapterStart(position, chapters) != null,
            message = message,
            dismissedStep = dismissedStep,
            debugStall = fakeStall,
        )
    }
}

/**
 * The player asks the library for the next episode's plan itself; the app
 * window leaves that plan alone.
 */
object PlayerPlans {
    @Volatile private var waitingFor: String? = null
    @Volatile private var taken: PlaybackPlan? = null
    fun expect(itemId: String) { waitingFor = itemId }
    fun take(plan: PlaybackPlan) { taken = plan; waitingFor = null }
    fun release() { waitingFor = null }
    fun owns(plan: PlaybackPlan) = plan === taken || plan.itemId == waitingFor
}
