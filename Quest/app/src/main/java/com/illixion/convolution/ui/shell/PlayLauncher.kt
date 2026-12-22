package com.illixion.convolution.ui.shell

import android.content.Context
import android.content.Intent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.illixion.convolution.HomePlayerActivity
import com.illixion.convolution.PlaybackSession
import com.illixion.convolution.PlayerActivity
import com.illixion.convolution.SpatialPlayerActivity
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.PlaybackPlan
import com.illixion.convolution.ui.contracts.PlayChoice
import com.illixion.convolution.ui.player.PlayerPlans
import org.json.JSONObject

/** Debug builds: how the developer fixture wants its first title opened. */
class LaunchFixture(val subtitleLanguage: String, val presentation: String, val startOver: Boolean)

/**
 * Play: asks the library for a plan, asks which subtitles when the title has
 * any and none were chosen, then opens the session and a player.
 */
class PlayLauncher(private val context: Context, private val library: LibraryApi, private var fixture: LaunchFixture?) {
    /** A plan waiting for the subtitle question. */
    var asking by mutableStateOf<PlaybackPlan?>(null)
        private set
    private var choice = PlayChoice()

    fun play(item: LibraryItem, choice: PlayChoice) {
        this.choice = choice
        library.play(item, choice.quality, choice.audioIndex, choice.burnSubtitleIndex,
            choice.startOver || fixture?.startOver == true, choice.remember, choice.audioFormat)
    }

    /** The library has a plan ready. */
    fun onPlan(plan: PlaybackPlan) {
        // The player asked for its next episode and opens it itself.
        if (PlayerPlans.owns(plan)) return
        library.playRequestHandled()
        val chosen = choice.subtitleIndex
        val developer = fixture
        when {
            chosen != null -> open(plan, chosen)
            developer != null -> open(plan, plan.subtitles.firstOrNull {
                it.playable && it.language == developer.subtitleLanguage }?.index ?: -1)
            plan.json.containsKey("burnSubtitleIndex") -> open(plan, -1)
            plan.selectableSubtitles.isNotEmpty() -> asking = plan
            else -> open(plan, -1)
        }
    }

    fun chooseSubtitle(index: Int) {
        val plan = asking ?: return
        asking = null
        if (plan.subtitles.firstOrNull { it.index == index }?.burnIn == true) {
            // A picture track needs a stream with it drawn in.
            val item = library.library.value.find(plan.itemId) ?: LibraryItem(plan.itemId, plan.title, ItemType.Other)
            library.play(item, choice.quality, choice.audioIndex, subtitleIndex = index,
                rememberQuality = choice.remember, audioFormat = choice.audioFormat)
        } else {
            open(plan, index)
        }
    }

    fun dismiss() {
        asking = null
        choice = PlayChoice()
    }

    /** Brings up a player for the session already open. */
    fun showPlayer() {
        if (PlaybackSession.current() != null) start(HomePlayerActivity::class.java)
    }

    /** The same session in the passthrough player. */
    fun showSpatialPlayer() {
        if (PlaybackSession.current() != null) start(SpatialPlayerActivity::class.java)
    }

    private fun open(plan: PlaybackPlan, subtitleIndex: Int) {
        PlaybackSession.open(context, JSONObject(
            if (choice.remember) library.chooseSubtitle(plan, subtitleIndex) else plan.sessionJson(subtitleIndex)))
        val type = when {
            choice.spatial || fixture?.presentation == "spatial" -> SpatialPlayerActivity::class.java
            fixture?.presentation == "native" -> PlayerActivity::class.java
            else -> HomePlayerActivity::class.java
        }
        fixture = null
        choice = PlayChoice()
        start(type)
    }

    private fun start(type: Class<*>) {
        val intent = Intent(context, type).setAction(Intent.ACTION_MAIN)
        if (type != HomePlayerActivity::class.java) intent.addCategory("com.oculus.intent.category.VR")
        context.startActivity(intent)
    }
}
