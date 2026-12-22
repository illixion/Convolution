package com.illixion.convolution.ui.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.BuildConfig
import com.illixion.convolution.R
import com.illixion.convolution.ui.contracts.AppContext
import com.illixion.convolution.ui.contracts.Page
import metavrx.uiset.compose.button.ButtonStyle
import metavrx.uiset.compose.button.LabelButton

/** What the app ships and under which licence: names and identifiers, the same in every language. */
private val LICENCES = listOf(
    "AndroidX, Jetpack Compose and Media3" to "Apache-2.0",
    "Kotlin, kotlinx.coroutines and kotlinx.serialization" to "Apache-2.0",
    "Meta VR SDK, Layout SDK and Spatial SDK" to "Meta Platforms SDK licence",
    "Khronos OpenXR loader" to "Apache-2.0",
    "LiteRT" to "Apache-2.0",
    "Depth Anything V2 Small (downloaded on request)" to "Apache-2.0",
    "Swift standard library and Foundation" to "Apache-2.0 with Runtime Library Exception",
    "ICU" to "Unicode Licence",
    "LLVM libc++" to "Apache-2.0 with LLVM Exceptions",
    "Bouncy Castle" to "Bouncy Castle Licence",
    "ZXing" to "Apache-2.0",
    "Monocypher" to "BSD-2-Clause or CC0-1.0",
)

@Composable
internal fun AboutSection(app: AppContext) {
    var licences by rememberSaveable { mutableStateOf(false) }
    SettingsCard(stringResource(R.string.app_name)) {
        Note(stringResource(R.string.settings_version, BuildConfig.VERSION_NAME,
            BuildConfig.VERSION_CODE.toString()), Modifier.testTag("settings-version"))
    }
    SettingsCard {
        ValueRow(stringResource(R.string.settings_licences), "", { licences = !licences },
            Modifier.testTag("settings-licences"))
        if (licences) Column { LICENCES.forEach { (name, licence) -> Note("$name — $licence") } }
    }
    if (BuildConfig.DEBUG) SettingsCard(stringResource(R.string.settings_developer)) {
        Actions {
            LabelButton(label = stringResource(R.string.shell_gallery), style = ButtonStyle.Secondary,
                modifier = Modifier.testTag("settings-gallery"),
                onClick = { app.navigation.push(Page.ComponentGallery) })
        }
    }
}
