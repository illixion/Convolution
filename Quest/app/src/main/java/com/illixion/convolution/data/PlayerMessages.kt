package com.illixion.convolution.data

import androidx.annotation.StringRes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.util.concurrent.atomic.AtomicLong

/** A one-line notice about the stream, shown in the player until it is dismissed or times out. */
data class PlayerMessage(val id: Long, @StringRes val text: Int)

/**
 * What the player has to say. Never an Android Toast: the Horizon shell draws one on a
 * huge display of its own, which costs gigabytes of GPU memory and gets apps killed.
 */
object PlayerMessages {
    private val ids = AtomicLong()
    private val current = MutableStateFlow<PlayerMessage?>(null)
    val state = current.asStateFlow()

    /** Replaces any message still showing. */
    @JvmStatic
    fun post(@StringRes text: Int) {
        current.value = PlayerMessage(ids.incrementAndGet(), text)
    }

    /** Takes down the message [id], unless a later one has replaced it. */
    fun dismiss(id: Long) {
        current.update { if (it?.id == id) null else it }
    }

    @JvmStatic
    fun clear() {
        current.value = null
    }
}
