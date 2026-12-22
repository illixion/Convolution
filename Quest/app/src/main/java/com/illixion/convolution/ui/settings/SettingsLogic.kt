package com.illixion.convolution.ui.settings

import com.illixion.convolution.data.DownloadEntry

/** The sections of Settings, in the order they are listed. */
enum class SettingsSection(val key: String) {
    Servers("servers"), Playback("playback"), Audio("audio"), Ai("ai"), Pictures("pictures"),
    Storage("storage"), About("about");

    companion object {
        fun of(key: String?) = entries.firstOrNull { it.key == key }
    }
}

/** Wide enough for the section list beside the section, in dp. */
const val TWO_PANE_WIDTH_DP = 640

private val LANGUAGES = listOf("eng", "jpn", "ger", "fre", "spa", "ita", "por", "rus", "chi", "kor")

/** The language codes offered, as files write them, plus [current] when it is another. */
fun languageChoices(current: String): List<String> =
    if (current.isEmpty() || current == "off" || current in LANGUAGES) LANGUAGES else LANGUAGES + current

private val SLIDESHOW_SECONDS = listOf(3, 5, 8, 10, 15, 30, 60)

/** The slideshow intervals offered, plus the one set now. */
fun intervalChoices(current: Int): List<Int> = (SLIDESHOW_SECONDS + current).distinct().sorted()

/** What stopped a Stash connection, so that it can be put right. */
enum class StashProblem { BadAddress, Unreachable, Refused, NotStash, BadReply, Other }

fun stashProblem(code: String): StashProblem = when {
    code == "invalid_address" || code == "invalid_command" -> StashProblem.BadAddress
    code == "network" || code == "timeout" -> StashProblem.Unreachable
    code == "http_401" || code == "http_403" -> StashProblem.Refused
    code.startsWith("http_") -> StashProblem.NotStash
    code == "bad_response" -> StashProblem.BadReply
    else -> StashProblem.Other
}

/** The status in "http_404". */
fun httpStatus(code: String): String = code.removePrefix("http_")

/** What the listed downloads take on the headset, in bytes. */
fun downloadedBytes(entries: List<DownloadEntry>): Long = entries.sumOf { it.bytesDownloaded.coerceAtLeast(0) }
