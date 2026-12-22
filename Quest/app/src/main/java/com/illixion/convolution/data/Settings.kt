package com.illixion.convolution.data

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** What happens when a stream can't keep up. */
enum class StallPolicy { LowerAndTell, Ask, Never }

enum class PlaybackInfoDisplay { Always, WhenOff, Never }

enum class SegmentSkipping { Button, Automatic }

enum class SubtitleSize { Small, Medium, Large }

enum class GridLayout { Square, Original }

/** Every preference, as one immutable snapshot. */
data class AppSettings(
    /** The last server signed in to, for the form. */
    val server: String = "",
    val userName: String = "",
    val quality: StreamQuality = StreamQuality.Auto,
    val stallPolicy: StallPolicy = StallPolicy.LowerAndTell,
    val playbackInfo: PlaybackInfoDisplay = PlaybackInfoDisplay.Always,
    val skipSegments: SegmentSkipping = SegmentSkipping.Button,
    val playNextEpisode: Boolean = true,
    val autoHideControls: Boolean = true,
    /** A language code; "" takes the file's default track. */
    val audioLanguage: String = "",
    /** The kind of sound asked for, whatever the picture's quality. */
    val audioFormat: AudioFormat = AudioFormat.Automatic,
    /** A language code; "" shows forced tracks only, "off" none at all. */
    val subtitleLanguage: String = "",
    val subtitleSize: SubtitleSize = SubtitleSize.Medium,
    val ai3dPhotos: Boolean = false,
    val ai3dSlideshows: Boolean = false,
    val ai3dVideos: Boolean = false,
    val smoothMotion: Boolean = true,
    val aiHdr: Boolean = true,
    val gridLayout: GridLayout = GridLayout.Square,
    val thumbnailTitles: Boolean = false,
    val slideshowSeconds: Int = 5,
    /** How Stash pictures are ordered, on the grids and in albums. */
    val stashSort: StashSort = StashSort.Added,
    val stashSortDescending: Boolean = true,
)

/** Switches the analysis features keep in their own preferences. */
interface Enhancements {
    var smoothMotion: Boolean
    var aiHdr: Boolean
}

/**
 * Preferences, persisted as they change. [store] is the first Quest build's
 * preference file, so its server, quality and subtitle language carry over.
 */
class SettingsRepository(private val store: KeyValueStore, private val enhancements: Enhancements? = null) {
    private val state = MutableStateFlow(load())
    val settings: StateFlow<AppSettings> = state.asStateFlow()
    val current: AppSettings get() = state.value

    /** Reads again what another screen may have written. */
    fun refresh() {
        state.value = load()
    }

    @Synchronized
    fun update(change: AppSettings.() -> AppSettings) {
        val old = state.value
        val new = old.change()
        if (new == old) return
        write(old, new)
        state.value = new
    }

    private inline fun <reified E : Enum<E>> choice(key: String, default: E): E =
        store.get(key)?.let { name -> enumValues<E>().firstOrNull { it.name == name } } ?: default

    private fun flag(key: String, default: Boolean) = store.get(key)?.toBooleanStrictOrNull() ?: default

    private fun load() = AppSettings().let { d ->
        AppSettings(
            server = store.get("server") ?: d.server,
            userName = store.get("userName") ?: d.userName,
            quality = StreamQuality.of(store.get("libraryQuality")),
            stallPolicy = choice("stallPolicy", d.stallPolicy),
            playbackInfo = choice("playbackInfo", d.playbackInfo),
            skipSegments = choice("skipSegments", d.skipSegments),
            playNextEpisode = flag("playNextEpisode", d.playNextEpisode),
            autoHideControls = flag("autoHideControls", d.autoHideControls),
            audioLanguage = store.get("audioLanguage") ?: d.audioLanguage,
            audioFormat = AudioFormat.of(store.get("audioFormat")),
            subtitleLanguage = store.get("subtitleLanguage") ?: d.subtitleLanguage,
            subtitleSize = choice("subtitleSize", d.subtitleSize),
            ai3dPhotos = flag("ai3dPhotos", d.ai3dPhotos),
            ai3dSlideshows = flag("ai3dSlideshows", d.ai3dSlideshows),
            ai3dVideos = flag("ai3dVideos", d.ai3dVideos),
            smoothMotion = enhancements?.smoothMotion ?: flag("smoothMotion", d.smoothMotion),
            aiHdr = enhancements?.aiHdr ?: flag("aiHdr", d.aiHdr),
            gridLayout = choice("gridLayout", d.gridLayout),
            thumbnailTitles = flag("thumbnailTitles", d.thumbnailTitles),
            slideshowSeconds = store.get("slideshowSeconds")?.toIntOrNull()?.coerceIn(2, 600) ?: d.slideshowSeconds,
            stashSort = choice("stashSort", d.stashSort),
            stashSortDescending = flag("stashSortDescending", d.stashSortDescending),
        )
    }

    private fun write(old: AppSettings, new: AppSettings) {
        fun put(key: String, before: Any, after: Any) {
            if (before != after) store.put(key, after.toString())
        }
        put("server", old.server, new.server)
        put("userName", old.userName, new.userName)
        if (old.quality != new.quality) store.put("libraryQuality", new.quality.wire)
        put("stallPolicy", old.stallPolicy, new.stallPolicy)
        put("playbackInfo", old.playbackInfo, new.playbackInfo)
        put("skipSegments", old.skipSegments, new.skipSegments)
        put("playNextEpisode", old.playNextEpisode, new.playNextEpisode)
        put("autoHideControls", old.autoHideControls, new.autoHideControls)
        put("audioLanguage", old.audioLanguage, new.audioLanguage)
        if (old.audioFormat != new.audioFormat) store.put("audioFormat", new.audioFormat.wire)
        put("subtitleLanguage", old.subtitleLanguage, new.subtitleLanguage)
        put("subtitleSize", old.subtitleSize, new.subtitleSize)
        put("ai3dPhotos", old.ai3dPhotos, new.ai3dPhotos)
        put("ai3dSlideshows", old.ai3dSlideshows, new.ai3dSlideshows)
        put("ai3dVideos", old.ai3dVideos, new.ai3dVideos)
        if (old.smoothMotion != new.smoothMotion) {
            enhancements?.smoothMotion = new.smoothMotion
            store.put("smoothMotion", new.smoothMotion.toString())
        }
        if (old.aiHdr != new.aiHdr) {
            enhancements?.aiHdr = new.aiHdr
            store.put("aiHdr", new.aiHdr.toString())
        }
        put("gridLayout", old.gridLayout, new.gridLayout)
        put("thumbnailTitles", old.thumbnailTitles, new.thumbnailTitles)
        put("slideshowSeconds", old.slideshowSeconds, new.slideshowSeconds)
        put("stashSort", old.stashSort, new.stashSort)
        put("stashSortDescending", old.stashSortDescending, new.stashSortDescending)
    }
}
