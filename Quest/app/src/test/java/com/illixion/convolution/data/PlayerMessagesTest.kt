package com.illixion.convolution.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

class PlayerMessagesTest {
    @Before fun reset() = PlayerMessages.clear()

    private val showing get() = PlayerMessages.state.value

    @Test fun aNewMessageReplacesTheOneShowing() {
        PlayerMessages.post(1)
        val first = showing!!
        PlayerMessages.post(1)
        assertNotEquals(first.id, showing!!.id)
    }

    @Test fun dismissTakesDownOnlyTheMessageItNames() {
        PlayerMessages.post(1)
        val first = showing!!
        PlayerMessages.post(2)
        PlayerMessages.dismiss(first.id)
        assertEquals(2, showing!!.text)
        PlayerMessages.dismiss(showing!!.id)
        assertNull(showing)
    }

    @Test fun idsKeepRisingAfterClear() {
        PlayerMessages.post(1)
        val first = showing!!.id
        PlayerMessages.clear()
        PlayerMessages.post(1)
        assertTrue(showing!!.id > first)
    }

    /** The Horizon shell draws a Toast on a huge display of its own: gigabytes of GPU memory. */
    @Test fun nothingUsesAToast() {
        val sources = File("src/main").walk().filter { it.extension == "kt" || it.extension == "java" }.toList()
        assertTrue(sources.isNotEmpty())
        val toast = Regex("""android\.widget\.Toast|\bToast\.makeText""")
        assertEquals(emptyList<String>(), sources.filter { toast.containsMatchIn(it.readText()) }.map { it.name })
    }
}
