package com.illixion.convolution.ui.library.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AuthState
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.ui.components.Ai3dControl
import com.illixion.convolution.ui.components.ErrorRow
import com.illixion.convolution.ui.components.IconAction
import com.illixion.convolution.ui.components.LoadingSkeleton
import com.illixion.convolution.ui.components.Skeleton
import com.illixion.convolution.ui.components.channelsText
import com.illixion.convolution.ui.components.clock
import com.illixion.convolution.ui.components.methodText
import com.illixion.convolution.ui.components.qualityText
import com.illixion.convolution.ui.components.soundFormatName
import com.illixion.convolution.ui.contracts.Ai3dReason
import com.illixion.convolution.ui.contracts.Ai3dState
import com.illixion.convolution.ui.contracts.Ai3dUi
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import com.illixion.convolution.ui.theme.Layout
import metavrx.uiset.compose.Text
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.theme.UiSetTheme
import metavrx.uiset.compose.theme.icons.Icons

/** The pickers that open beside the page. */
private enum class Panel { Audio, Subtitles, Quality, Info }

/** A movie, episode or video. */
@Composable
fun DetailRoute(app: AppContext, itemId: String) {
    val state by app.library.library.collectAsState()
    val auth by app.library.auth.collectAsState()
    val downloads by app.library.downloads.collectAsState()
    val settings by app.library.settings.collectAsState()
    val offline = auth !is AuthState.SignedIn

    // Choices apply to this play only; they stay while the page is on the stack.
    var audioIndex by rememberSaveable(itemId) { mutableStateOf<Int?>(null) }
    var subtitleIndex by rememberSaveable(itemId) { mutableStateOf<Int?>(null) }
    var quality by rememberSaveable(itemId) { mutableStateOf<StreamQuality?>(null) }
    var audioFormat by rememberSaveable(itemId) { mutableStateOf<AudioFormat?>(null) }
    var usualAudio by rememberSaveable(itemId) { mutableStateOf<Int?>(null) }
    var panel by rememberSaveable(itemId) { mutableStateOf<Panel?>(null) }

    val detail = state.details[itemId]
    val info = detail?.info
    val burned = burnedSubtitle(info?.subtitles.orEmpty(), subtitleIndex)
    LaunchedEffect(itemId, offline, audioIndex, burned, audioFormat) {
        if (!offline) app.library.openDetail(itemId, audioIndex, burned, audioFormat)
    }
    LaunchedEffect(info?.audioIndex) { if (audioIndex == null) usualAudio = info?.audioIndex }

    val download = downloads.firstOrNull { it.item.id == itemId }
    val shown = detail?.item ?: state.find(itemId) ?: download?.item
    if (shown == null) {
        TitlePage("", "detail-screen", onBack = { app.navigation.back() }) {
            item {
                val error = detail?.error
                val below = Modifier.padding(start = Layout.gutter, end = Layout.gutter, top = 72.dp)
                if (error == null && !offline) LoadingSkeleton(below)
                else ErrorRow(stringResource(R.string.detail_load_failed), stringResource(R.string.common_try_again),
                    { if (offline) app.library.reconnect() else app.library.openDetail(itemId) }, below)
            }
        }
        return
    }

    val choices = DetailChoices(audioIndex, subtitleIndex, quality, audioFormat)
    val shownFormat = audioFormat ?: settings.audioFormat
    val shownQuality = quality ?: settings.quality
    val fromDownload = playsFromDownload(download, choices, burned)
    val selected = info?.let { selectedSubtitle(it.subtitles, settings.subtitleLanguage, subtitleIndex) } ?: -1
    val plays = info?.let { playsAs(it, shownQuality, fromDownload, audioIndex) }
    val playsLine = plays?.let { playsAsText(it) }.orEmpty()
    // Offline there's nothing to play until the server is back, unless it's here.
    val canPlay = !offline || download?.status == DownloadStatus.Ready
    val busy = state.preparingItemId != null
    val series = state.series[shown.seriesId]?.series
    val backdrop = shown.takeIf { it.backdropTag != null } ?: series?.takeIf { it.backdropTag != null } ?: shown

    fun play(startOver: Boolean = false) =
        app.play(shown, detailPlayChoice(choices, info, settings.subtitleLanguage, startOver))

    TitlePage(shown.name, "detail-screen", onBack = { app.navigation.back() }) {
        item("hero") {
            Hero(app.library, shown, backdrop, shown.name, titleFacts(shown),
                badgeWords(detailBadges(shown, info, audioIndex)))
        }
        item("actions") {
            ActionRow {
                if (canPlay) {
                    val resume = shown.resumeSeconds
                    ActionButton(
                        if (resume != null) stringResource(R.string.detail_resume_time, clock(resume))
                        else stringResource(R.string.detail_play),
                        Icons.Regular.Play, "detail-play", { play() }, primary = true, enabled = !busy)
                    if (resume != null) ActionButton(stringResource(R.string.detail_start_over),
                        Icons.Regular.Replay, "detail-start-over", { play(startOver = true) }, enabled = !busy)
                }
                DownloadControl(app.library, shown, download, offline, enabled = !busy)
                if (!offline) MarkButtons(app.library, shown)
                if (shown.type == ItemType.Episode && shown.seriesId.isNotEmpty() && shown.seriesName.isNotEmpty()) {
                    ActionButton(stringResource(R.string.detail_go_to_series, shown.seriesName), null,
                        "detail-go-series", { app.navigation.push(Page.Series(shown.seriesId)) })
                }
            }
        }
        if (download?.warnings?.isNotEmpty() == true) item("download-warning") {
            Note(stringResource(R.string.common_may_not_play), warning = true)
        }
        if (!canPlay) item("needs-server") {
            Note(stringResource(R.string.detail_needs_server), Modifier.testTag("detail-needs-server"))
        }
        item("choices") {
            ActionRow {
                if (info != null && !offline) {
                    if (info.audioTracks.isNotEmpty()) {
                        // "English 5.1"; a track with no language or title goes by its codec.
                        val track = playingTrack(info, audioIndex)?.let {
                            listOf(trackName(it.language, it.title, audioCodecLabel(it.codec, it.profile)),
                                surroundLabel(it.layout, it.channels)).filter(String::isNotEmpty).joinToString(" ")
                        }.orEmpty()
                        // A format that isn't the usual one is part of what Play will do.
                        val name = if (shownFormat == AudioFormat.Automatic) track
                            else "$track · ${soundFormatName(shownFormat)}"
                        ActionButton(stringResource(R.string.detail_audio_choice, name), null, "detail-audio",
                            { panel = Panel.Audio })
                    }
                    if (info.subtitles.isNotEmpty()) {
                        val position = info.subtitles.indexOfFirst { it.index == selected }
                        val track = info.subtitles.getOrNull(position)
                        val name = if (track == null) stringResource(R.string.common_subtitles_off)
                            else trackName(track.language, track.title,
                                stringResource(R.string.detail_track_number, (position + 1).toString()))
                        ActionButton(stringResource(R.string.detail_subtitle_choice, name), null, "detail-subtitles",
                            { panel = Panel.Subtitles })
                    }
                    ActionButton(stringResource(R.string.detail_quality_choice, qualityText(shownQuality)), null,
                        "detail-quality", { panel = Panel.Quality })
                } else if (!offline && detail?.loading == true) {
                    repeat(3) { Skeleton(Modifier.width(140.dp).height(Layout.minTarget)) }
                }
            }
        }
        item("view") { ViewChoice(shown, info) }
        if (plays != null) item("plays-as") {
            Row(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.common_info_plays_as, playsLine),
                    Modifier.weight(1f).testTag("detail-plays-as"), style = UiSetTheme.typography.bodySmallStrong,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                IconAction(Icons.Regular.Info, stringResource(R.string.detail_info), { panel = Panel.Info },
                    Modifier.testTag("detail-info"), style = ButtonStyle.Secondary)
            }
        }
        if (info == null && detail?.error != null && !offline) item("facts-failed") {
            ErrorRow(stringResource(R.string.detail_facts_failed), stringResource(R.string.common_try_again),
                { app.library.openDetail(itemId, audioIndex, burned, audioFormat) },
                Modifier.padding(horizontal = Layout.gutter))
        }
        item("overview") { Overview(shown.overview) }
        item("similar") { MoreLikeThis(app, detail?.similar.orEmpty().filter { it.id != shown.id }) }
        item("about") { About(shown) }
    }

    val open = panel
    if (open != null && info != null) {
        val close = { panel = null }
        when (open) {
            Panel.Audio -> AudioPanel(info, audioIndex, shownFormat, { chosen ->
                audioIndex = chosen.takeIf { it != usualAudio }
                close()
            }, { chosen ->
                audioFormat = chosen.takeIf { it != settings.audioFormat }
                close()
            }, close)
            Panel.Subtitles -> SubtitlePanel(info, selected, { subtitleIndex = it; close() }, close)
            Panel.Quality -> QualityPanel(info, audioIndex, shownQuality, { chosen ->
                quality = chosen.takeIf { it != settings.quality }
                close()
            }, close)
            Panel.Info -> InfoPanel(info, predictedStream(info,
                if (fromDownload) StreamQuality.Original else shownQuality), playsLine, close)
        }
    }
}

/** A line of plain words under the buttons. */
@Composable
private fun Note(text: String, modifier: Modifier = Modifier, warning: Boolean = false) {
    Text(text, modifier.padding(horizontal = Layout.gutter), style = UiSetTheme.typography.bodySmall,
        color = if (warning) UiSetTheme.colorScheme.warning.content
            else UiSetTheme.colorScheme.background.content.secondary)
}

/** 2D or AI 3D (2D or 3D for a file that carries both eyes). It says why when 3D can't be had. */
@Composable
private fun ViewChoice(item: LibraryItem, info: MediaInfo?) {
    val stereo = playsInStereo(item, info)
    Row(Modifier.fillMaxWidth().padding(horizontal = Layout.gutter),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(stringResource(R.string.detail_view), style = UiSetTheme.typography.label)
        Ai3dControl(
            Ai3dUi(stereo, Ai3dState.Unavailable(
                if (stereo) Ai3dReason.AlreadyStereo else Ai3dReason.NotYetForVideo)),
            onSelect = {}, stereoSource = stereo, flatEnabled = !stereo)
        val note = when {
            stereo -> stringResource(R.string.detail_plays_in_3d)
            isStereo(item, info) -> stringResource(R.string.detail_mvc_flat)
            else -> null
        }
        note?.let {
            Text(it, style = UiSetTheme.typography.bodySmall,
                color = UiSetTheme.colorScheme.background.content.secondary)
        }
    }
}

/** "Direct Play · HEVC Main 10 · HDR10 shown as SDR · 5.1". Object audio is never claimed. */
@Composable
private fun playsAsText(plays: PlaysAs): String {
    val range = when (plays.rangeShown) {
        RangeShown.AsIs -> plays.range
        RangeShown.OnSdrDisplay -> stringResource(R.string.detail_shown_as_sdr, plays.range)
        RangeShown.ConvertedToSdr -> stringResource(R.string.detail_converted_sdr, plays.range)
        RangeShown.BaseLayerOnly -> stringResource(R.string.detail_base_layer, plays.range)
    }
    return listOf(methodText(plays.method, plays.downloaded), plays.picture, range,
        channelsText(layoutName(plays.layout, plays.channels), plays.channels)).filter(String::isNotEmpty).joinToString(" · ")
}
