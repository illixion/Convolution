package com.illixion.convolution.ui.player

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.data.NowPlayingState
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.channelsText
import com.illixion.convolution.ui.components.codecText
import com.illixion.convolution.ui.components.methodText
import com.illixion.convolution.ui.components.qualityText
import com.illixion.convolution.ui.components.rangeText
import com.illixion.convolution.ui.components.reasonText
import com.illixion.convolution.ui.components.resolutionText
import com.illixion.convolution.ui.contracts.PlaybackInfoUi
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/** Words and numbers for the player. */

@Composable
fun skipLabel(kind: String): String = stringResource(when (kind) {
    "intro" -> R.string.player_skip_intro
    "recap" -> R.string.player_skip_recap
    "outro" -> R.string.player_skip_credits
    "preview" -> R.string.player_skip_preview
    "commercial" -> R.string.player_skip_ad
    else -> R.string.player_skip_segment
})

/** The quality button: the level, and after a step the level it fell to. */
@Composable
fun qualityButtonText(now: NowPlayingState?): String {
    val auto = stringResource(R.string.common_quality_auto)
    if (now == null) return auto
    val step = stepSuffix(now.autoQuality, now.quality)
    return when {
        step != null -> "$auto · $step"
        now.autoQuality -> auto
        else -> qualityText(now.quality)
    }
}

/** 23.976 as "23.976", 24.0 as "24". */
fun frameRateText(rate: Double): String =
    if (abs(rate - rate.roundToInt()) < 0.0005) rate.roundToInt().toString()
    else String.format(Locale.ROOT, "%.3f", rate).trimEnd('0').trimEnd('.')

/** Codec and channels: "AAC 5.1". */
@Composable
fun soundText(codec: String, channels: Int): String =
    listOf(codecText(codec), channelsText("", channels)).filter(String::isNotEmpty).joinToString(" ")

/** The chip's three lines: the route, what is on screen and in the stream, and why it isn't the file. */
@Composable
fun chipLines(info: PlaybackInfoUi, facts: ChipFacts): List<String> {
    val route = methodText(info.method, info.offline)
    val size = resolutionText(facts.width, facts.height)
    val rate = if (facts.frameRate > 0) stringResource(R.string.player_fps, frameRateText(facts.frameRate)) else ""
    val range = facts.range?.let { if (facts.shownAsSdr) "${rangeText(it)}→SDR" else rangeText(it) }.orEmpty()
    val sound = soundText(facts.audioCodec, facts.audioChannels)
    val second = listOf(size, rate, range, sound).filter(String::isNotEmpty).joinToString(" · ")
    // A forced step is the news; the panel keeps the rest.
    val why = if (facts.stalled) stringResource(R.string.player_chip_stalled)
        else info.reasons.firstOrNull()?.let { reasonText(it) }.orEmpty()
    return listOf(route, second, why).filter(String::isNotEmpty)
}

/** A level's second line in the quality picker: what the server would do to this title. */
@Composable
fun costText(cost: LevelCost): String = when (cost.method) {
    StreamMethod.DirectPlay -> stringResource(R.string.player_cost_file)
    StreamMethod.Remux -> stringResource(R.string.player_cost_remux)
    StreamMethod.AudioTranscode -> listOfNotNull(
        stringResource(R.string.player_cost_sound, soundText(cost.audioCodec, cost.audioChannels)),
        stringResource(R.string.player_cost_objects_lost).takeIf { cost.objectsLost },
        stringResource(R.string.player_cost_downmixed).takeIf { cost.downmixed },
    ).joinToString("; ")
    StreamMethod.VideoTranscode -> {
        val picture = listOf(codecText(cost.videoCodec), if (cost.height > 0) "${cost.height}p" else "")
            .filter(String::isNotEmpty).joinToString(" ")
        val sound = soundText(cost.audioCodec, cost.audioChannels)
        listOfNotNull(
            stringResource(R.string.player_cost_converts,
                listOf(picture, sound).filter(String::isNotEmpty).joinToString(" + ")),
            stringResource(R.string.player_cost_hdr_lost).takeIf { cost.hdrLost },
            stringResource(R.string.player_cost_objects_lost).takeIf { cost.objectsLost },
            stringResource(R.string.player_cost_downmixed).takeIf { cost.downmixed },
        ).joinToString("; ")
    }
}

/** How the picture is put to the eyes. [packing] is PlaybackSession's. */
@Composable
fun presentationText(packing: Int): String = stringResource(when (packing) {
    1, 2 -> R.string.player_shown_sbs
    3, 4 -> R.string.player_shown_top_bottom
    else -> R.string.player_shown_2d
})
