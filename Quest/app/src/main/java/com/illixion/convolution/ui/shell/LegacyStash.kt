package com.illixion.convolution.ui.shell

import android.content.Context
import com.illixion.convolution.SecureStore
import com.illixion.convolution.SetupStore
import com.illixion.convolution.StashConnection

/**
 * The first builds saved the Stash server in their own preferences. Moved into
 * Device Setup's store once, where the repository reads it.
 */
fun migrateLegacyStash(context: Context) {
    try {
        val preferences = context.getSharedPreferences("stash", Context.MODE_PRIVATE)
        val server = preferences.getString("server", null)?.takeIf { it.isNotBlank() } ?: return
        val store = SetupStore(context)
        if (store.stash() == null) {
            val key = SecureStore(context, "stash-secrets").get("apiKey").orEmpty()
            store.saveStash(StashConnection(server, key))
        }
        preferences.edit().remove("server").apply()
    } catch (_: Exception) {
        // Left for the next start; the person can also set the server up again.
    }
}
