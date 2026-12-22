package com.illixion.convolution.ui.settings

import android.text.format.Formatter
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R
import com.illixion.convolution.ui.components.ConfirmDialog
import com.illixion.convolution.ui.components.PosterCache
import com.illixion.convolution.ui.components.SignedImages
import com.illixion.convolution.ui.contracts.AppContext
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/** What Convolution keeps on the headset, and clearing it. */
@Composable
internal fun StorageSection(app: AppContext) {
    val context = LocalContext.current
    val downloads by app.library.downloads.collectAsState()
    var deleting by remember { mutableStateOf(false) }
    var images by remember { mutableStateOf(SignedImages.sizeBytes + PosterCache.size()) }
    val model = rememberDepthModel()
    LaunchedEffect(Unit) { app.library.refreshDownloads() }
    val used = Formatter.formatShortFileSize(context, downloadedBytes(downloads))

    SettingsCard(stringResource(R.string.settings_downloads)) {
        Note(if (downloads.isEmpty()) stringResource(R.string.settings_downloads_none)
            else stringResource(R.string.settings_downloads_used, downloads.size.toString(), used),
            Modifier.testTag("settings-downloads-used"))
        Actions {
            LabelButton(label = stringResource(R.string.settings_downloads_delete_all), style = ButtonStyle.Secondary,
                enabled = downloads.isNotEmpty(), modifier = Modifier.testTag("settings-delete-downloads"),
                onClick = { deleting = true })
        }
    }
    SettingsCard(stringResource(R.string.settings_images)) {
        Note(stringResource(R.string.settings_images_used, Formatter.formatShortFileSize(context, images.toLong())),
            Modifier.testTag("settings-images-used"))
        Actions {
            LabelButton(label = stringResource(R.string.settings_images_clear), style = ButtonStyle.Secondary,
                enabled = images > 0, modifier = Modifier.testTag("settings-clear-images"), onClick = {
                    SignedImages.evictAll()
                    PosterCache.evictAll()
                    images = SignedImages.sizeBytes + PosterCache.size()
                })
        }
    }
    DepthModelCard(model, onDelete = {
        app.library.updateSettings { copy(ai3dPhotos = false, ai3dSlideshows = false) }
    })
    if (deleting) ConfirmDialog(
        title = stringResource(R.string.settings_downloads_delete_title),
        message = stringResource(R.string.settings_downloads_delete_message, used),
        confirmLabel = stringResource(R.string.settings_downloads_delete_all),
        destructive = true,
        onConfirm = {
            deleting = false
            downloads.forEach(app.library::removeDownload)
        },
        onDismiss = { deleting = false },
    )
}
