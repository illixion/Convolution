package com.illixion.convolution.ui.contracts

import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.StashRepository
import com.illixion.convolution.data.StreamQuality

/**
 * What a screen's Route gets from the shell. Screens themselves take only their
 * state and actions; live playback state is `data.NowPlaying.state`.
 */
interface AppContext {
    val library: LibraryApi
    val stash: StashRepository
    val navigation: Navigation
    /** The playing title's controls. */
    val playback: PlayerActions

    /** Prepares [item] and opens a player. */
    fun play(item: LibraryItem, choice: PlayChoice = PlayChoice())
}

/** What was chosen before pressing Play. Anything left null is decided by the settings. */
data class PlayChoice(
    val quality: StreamQuality? = null,
    val audioIndex: Int? = null,
    /** The kind of sound asked for; null takes the setting. */
    val audioFormat: AudioFormat? = null,
    /**
     * The text subtitle track to show, or -1 for none. Null asks, when the title
     * has any tracks to ask about, so a screen with its own picker sets this.
     */
    val subtitleIndex: Int? = null,
    /** A picture subtitle track for the server to draw into the video. */
    val burnSubtitleIndex: Int? = null,
    val startOver: Boolean = false,
    /** Opens the passthrough player instead of a window. */
    val spatial: Boolean = false,
    /**
     * Whether the quality and the subtitle language become the new defaults.
     * A title page's choices are for this play only.
     */
    val remember: Boolean = true,
)
