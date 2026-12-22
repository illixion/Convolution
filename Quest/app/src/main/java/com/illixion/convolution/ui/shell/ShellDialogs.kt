package com.illixion.convolution.ui.shell

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.collectAsState
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.illixion.convolution.R
import com.illixion.convolution.data.Action
import com.illixion.convolution.data.LibraryApi
import com.illixion.convolution.data.Notice
import com.illixion.convolution.data.preferredSubtitle
import com.illixion.convolution.ui.components.Banner
import com.illixion.convolution.ui.components.Choice
import com.illixion.convolution.ui.components.ChoiceDialog
import kotlinx.coroutines.delay
import metavrx.uiset.compose.theme.icons.Icons

/** Which subtitles, before a title that has some opens. */
@Composable
fun SubtitleQuestion(launcher: PlayLauncher, library: LibraryApi) {
    val plan = launcher.asking ?: return
    val preferred = preferredSubtitle(plan.subtitles, library.settings.value.subtitleLanguage)
    val off = stringResource(R.string.common_subtitles_off)
    val choices = buildList {
        add(Choice("-1", off))
        plan.selectableSubtitles.forEach { track ->
            val name = if (track.burnIn) stringResource(R.string.common_burned_in, track.name) else track.name
            add(Choice(track.index.toString(),
                if (track == preferred) stringResource(R.string.common_preferred, name) else name))
        }
    }
    ChoiceDialog(stringResource(R.string.shell_subtitles_title), choices, preferred?.index?.toString(),
        onSelect = { launcher.chooseSubtitle(it.toInt()) }, onDismiss = launcher::dismiss)
}

/** What the library has to say, briefly; a failure stays until dismissed. */
@Composable
fun NoticeBanner(library: LibraryApi, modifier: Modifier = Modifier) {
    val notice by library.notice.collectAsState()
    var shown by remember { mutableStateOf<Notice?>(null) }
    LaunchedEffect(notice) {
        // Sign-in says its own failures, and "Connected" says nothing.
        shown = notice?.takeUnless { it == Notice.Connected || (it is Notice.Failed && it.action == Action.SignIn) }
        if (shown != null && shown !is Notice.Failed) {
            delay(4000)
            shown = null
        }
    }
    val current = shown ?: return
    val failed = current is Notice.Failed
    Box(modifier.padding(16.dp).widthIn(max = 560.dp)) {
        Banner(noticeText(current), icon = if (failed) Icons.Regular.Error else Icons.Regular.Info,
            dismissLabel = if (failed) stringResource(R.string.common_dismiss) else null, onDismiss = { shown = null })
    }
}

@Composable
private fun noticeText(notice: Notice): String = when (notice) {
    Notice.Connected -> stringResource(R.string.shell_notice_connected)
    Notice.LibraryUpdated -> stringResource(R.string.shell_notice_library_updated)
    is Notice.Preparing -> stringResource(if (notice.action == Action.Download)
        R.string.shell_notice_preparing_download else R.string.shell_notice_preparing_playback)
    Notice.DownloadQueued -> stringResource(R.string.shell_notice_download_queued)
    Notice.DownloadRemoved -> stringResource(R.string.shell_notice_download_removed)
    is Notice.Failed -> if (notice.error.code == "not_signed_in")
        stringResource(R.string.shell_notice_sign_in_first) else notice.error.message
}
