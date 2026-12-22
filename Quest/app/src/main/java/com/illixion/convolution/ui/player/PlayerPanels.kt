package com.illixion.convolution.ui.player

import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioTrack
import com.illixion.convolution.data.SubtitleSize
import com.illixion.convolution.ui.components.OptionRow
import com.illixion.convolution.ui.components.QualityPicker
import com.illixion.convolution.ui.components.SectionHeader
import com.illixion.convolution.ui.components.SegmentedRow
import com.illixion.convolution.ui.components.SidePanel
import com.illixion.convolution.ui.components.SoundFormatPicker
import com.illixion.convolution.ui.components.SpeedPicker
import com.illixion.convolution.ui.components.TrackPicker
import com.illixion.convolution.ui.components.clock
import com.illixion.convolution.ui.components.soundRows
import com.illixion.convolution.ui.contracts.TrackUi
import com.illixion.convolution.ui.contracts.audioTracksUi
import com.illixion.convolution.ui.contracts.qualitiesUi
import com.illixion.convolution.data.StreamQuality
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.theme.UiSetTheme

/** Which picker is open beside the player. */
enum class PlayerPanel { Audio, Subtitles, Quality, Speed, Chapters, More, Info }

@Composable
fun panelTitle(panel: PlayerPanel): String = stringResource(when (panel) {
    PlayerPanel.Audio -> R.string.common_audio
    PlayerPanel.Subtitles -> R.string.common_subtitles
    PlayerPanel.Quality -> R.string.common_quality
    PlayerPanel.Speed -> R.string.common_speed
    PlayerPanel.Chapters -> R.string.player_chapters
    PlayerPanel.More -> R.string.player_more
    PlayerPanel.Info -> R.string.common_info_title
})

/** The open picker as a window beside the player (or a sheet where there is none). */
@Composable
fun PlayerPanelHost(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val panel = state.panel ?: return
    SidePanel("player-panel", panelTitle(panel), callbacks::closePanel) { PlayerPanelContent(panel, state, callbacks) }
}

@Composable
fun ColumnScope.PlayerPanelContent(panel: PlayerPanel, state: PlayerViewState, callbacks: PlayerCallbacks) {
    when (panel) {
        PlayerPanel.Audio -> AudioPanel(state, callbacks)
        PlayerPanel.Subtitles -> SubtitlePanel(state, callbacks)
        PlayerPanel.Quality -> QualityPanel(state, callbacks)
        PlayerPanel.Speed -> SpeedPicker(state.speed) { callbacks.playback.setSpeed(it); callbacks.closePanel() }
        PlayerPanel.Chapters -> ChaptersPanel(state, callbacks)
        PlayerPanel.More -> MorePanel(state, callbacks)
        PlayerPanel.Info -> PlayerInfo(state)
    }
}

@Composable
private fun ColumnScope.AudioPanel(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val now = state.now ?: return
    val tracks = audioTracksUi(now.audioTracks, now.audioIndex).map { it.copy(name = plainName(it.name)) }
    TrackPicker(tracks, callbacks.playback::selectAudio,
        extra = { ui -> now.audioTracks.firstOrNull { it.index == ui.index }?.let { audioDetails(it) } })
    SectionHeader(stringResource(R.string.common_sound_format))
    if (now.offline) Text(stringResource(R.string.common_sound_offline), style = UiSetTheme.typography.bodySmall)
    else SoundFormatPicker(soundRows(now.audioFormat, now.audioFormats, now.stream.audioFormatReason), {
        callbacks.playback.selectAudioFormat(it)
        callbacks.closePanel()
    }, "player-sound")
}

/** "48 kHz · 640 kbps · Default", and for objects, that they aren't rendered here. */
@Composable
private fun audioDetails(track: AudioTrack): String? {
    val parts = buildList {
        if (track.sampleRate > 0) add(stringResource(R.string.player_khz, (track.sampleRate / 1000.0).let {
            if (it % 1.0 == 0.0) it.toInt().toString() else it.toString() }))
        if (track.bitrate > 0) add(stringResource(R.string.player_kbps, (track.bitrate / 1000).toString()))
        if (track.isDefault) add(stringResource(R.string.player_default_track))
        if (track.spatialFormat != null) add(stringResource(R.string.player_object_not_rendered))
    }
    return parts.joinToString(" · ").takeIf { it.isNotEmpty() }
}

@Composable
private fun ColumnScope.SubtitlePanel(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val now = state.now ?: return
    val rows = subtitleRows(now.subtitles, now.subtitleIndex, now.offline)
    val reasons = rows.associate { row ->
        row.track.index to when (row.blocked) {
            SubtitleBlock.PictureTrack -> stringResource(R.string.player_sub_picture)
            SubtitleBlock.NeedsServer -> stringResource(R.string.player_sub_needs_server)
            null -> null
        }
    }
    val tracks = rows.map {
        TrackUi(it.track.index, it.track.name, it.track.language, it.selected, codec = it.track.codec,
            burnIn = it.track.burnIn, forced = it.track.forced)
    }
    TrackPicker(tracks, callbacks.playback::selectSubtitle, subtitles = true,
        extra = { reasons[it.index] }, enabled = { reasons[it.index] == null })
}

@Composable
private fun ColumnScope.QualityPanel(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val now = state.now ?: return
    if (now.offline) {
        Text(stringResource(R.string.player_quality_offline), style = UiSetTheme.typography.body)
        return
    }
    val levels = state.info?.levels.orEmpty()
    val selected = if (now.autoQuality) StreamQuality.Auto else now.quality
    QualityPicker(qualitiesUi(selected, levels), { callbacks.playback.selectQuality(it); callbacks.closePanel() },
        cost = { ui -> levels.firstOrNull { it.quality == ui.quality }?.let { costText(levelCost(it)) } })
}

@Composable
private fun ColumnScope.ChaptersPanel(state: PlayerViewState, callbacks: PlayerCallbacks) {
    val chapters = state.now?.chapters.orEmpty()
    val here = currentChapter(state.positionSeconds, chapters)
    chapters.forEachIndexed { index, chapter ->
        OptionRow(
            chapter.title.ifEmpty { stringResource(R.string.player_chapter_number, (index + 1).toString()) },
            selected = index == here, subtitle = clock(chapter.startSeconds),
            onClick = { callbacks.playback.seekTo(chapter.startSeconds); callbacks.closePanel() },
            modifier = Modifier.testTag("chapter-$index"))
    }
}

@Composable
private fun ColumnScope.MorePanel(state: PlayerViewState, callbacks: PlayerCallbacks) {
    OptionRow(stringResource(R.string.player_start_over), selected = false,
        onClick = { callbacks.playback.seekTo(0.0); callbacks.closePanel() },
        modifier = Modifier.testTag("more-start-over"), enabled = state.error == null)
    state.watched?.let { watched ->
        OptionRow(stringResource(if (watched) R.string.player_mark_unwatched else R.string.player_mark_watched),
            selected = false, onClick = { callbacks.setWatched(!watched); callbacks.closePanel() },
            modifier = Modifier.testTag("more-watched"))
    }
    if (state.now?.chapters?.isNotEmpty() == true) {
        OptionRow(stringResource(R.string.player_chapters), selected = false,
            onClick = { callbacks.open(PlayerPanel.Chapters) }, modifier = Modifier.testTag("more-chapters"))
    }
    OptionRow(stringResource(R.string.common_info_title), selected = false,
        onClick = { callbacks.open(PlayerPanel.Info) }, modifier = Modifier.testTag("more-info"))
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(stringResource(R.string.player_subtitle_size), style = UiSetTheme.typography.bodySmallStrong)
        val sizes = SubtitleSize.entries
        SegmentedRow(
            listOf(stringResource(R.string.player_size_small), stringResource(R.string.player_size_medium),
                stringResource(R.string.player_size_large)),
            sizes.indexOf(state.settings.subtitleSize), { callbacks.setSubtitleSize(sizes[it]) }, tag = "subtitle-size")
    }
    if (BuildConfig.DEBUG) {
        OptionRow(stringResource(R.string.player_debug_stall), selected = false,
            onClick = { callbacks.debugStall(); callbacks.closePanel() }, modifier = Modifier.testTag("more-debug-stall"))
    }
}
