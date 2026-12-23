package com.illixion.convolution.data

import java.util.Locale

/** ISO 639-2's second set of codes, which files use as often as the first. */
private val BIBLIOGRAPHIC = mapOf(
    "alb" to "sq", "arm" to "hy", "baq" to "eu", "bur" to "my", "chi" to "zh", "cze" to "cs", "dut" to "nl",
    "fre" to "fr", "geo" to "ka", "ger" to "de", "gre" to "el", "ice" to "is", "mac" to "mk", "mao" to "mi",
    "may" to "ms", "per" to "fa", "rum" to "ro", "slo" to "sk", "tib" to "bo", "wel" to "cy",
)

/** Three-letter codes, either set, to the two-letter one. */
internal val THREE_LETTER: Map<String, String> by lazy {
    Locale.getISOLanguages().mapNotNull { code ->
        runCatching { Locale.forLanguageTag(code).isO3Language to code }.getOrNull()
    }.toMap() + BIBLIOGRAPHIC
}

/** One key for every spelling of a language: "ger", "deu" and "de" are the same. */
fun languageKey(code: String): String {
    val tag = code.trim().lowercase(Locale.ROOT)
    return if (tag.length == 3) THREE_LETTER[tag] ?: tag else tag
}
