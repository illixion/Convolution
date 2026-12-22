package com.illixion.convolution.ui.settings

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.illixion.convolution.R

/** Why Stash couldn't be reached, in words that say what to change. */
@Composable
internal fun stashProblemText(code: String): String = when (stashProblem(code)) {
    StashProblem.BadAddress -> stringResource(R.string.settings_stash_error_url)
    StashProblem.Unreachable -> stringResource(R.string.settings_stash_error_unreachable)
    StashProblem.Refused -> stringResource(R.string.settings_stash_error_refused)
    StashProblem.NotStash -> stringResource(R.string.settings_stash_error_not_stash, httpStatus(code))
    StashProblem.BadReply -> stringResource(R.string.settings_stash_error_reply)
    StashProblem.Other -> stringResource(R.string.settings_stash_error_other)
}
