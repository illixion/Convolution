package com.illixion.convolution.ui.pictures

import com.illixion.convolution.data.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** Going between the grid and an album must not fetch either again. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class StashListKeepingTest {
    private val requests = mutableListOf<JsonObject>()
    private var now = 0L
    private val scope = CoroutineScope(UnconfinedTestDispatcher(TestCoroutineScheduler()) + SupervisorJob())

    private val core = CoreTransport { request ->
        val json = Json.parseToJsonElement(request).jsonObject
        requests += json
        val id = json["parentID"]?.jsonPrimitive?.content ?: json["text"]?.jsonPrimitive?.content ?: "all"
        buildJsonObject {
            put("protocolVersion", 1)
            put("requestID", json.getValue("requestID"))
            put("count", 1)
            putJsonArray("items") { addJsonObject { put("id", "p-$id") } }
        }.toString()
    }

    private var credential: StashCredential? = StashCredential("http://stash.test", "")
    private val repository = StashRepository(CoreClient(core), object : StashCredentialStore {
        override fun load() = credential
        override fun save(credential: StashCredential) { this@StashListKeepingTest.credential = credential }
        override fun forget() { credential = null }
    }, scope) { now }.also { it.refresh() }

    @After fun tearDown() = scope.cancel()

    private fun shown() = repository.stash.value.pictures.items.map { it.id }
    private fun pictureRequests() = requests.count { it["operation"]?.jsonPrimitive?.content == "stashPictures" }

    @Test fun goingBackToAListAsksNothing() {
        repository.show(StashQuery())
        repository.show(StashQuery(albumId = "1"))
        assertEquals(listOf("p-1"), shown())
        repository.show(StashQuery())
        assertEquals(listOf("p-all"), shown())
        repository.show(StashQuery(albumId = "1"))
        assertEquals(listOf("p-1"), shown())
        assertEquals(2, pictureRequests())
        assertEquals(StashQuery(albumId = "1"), repository.stash.value.query)
    }

    @Test fun anOrderIsItsOwnList() {
        repository.show(StashQuery())
        repository.show(StashQuery(sort = StashSort.Title, descending = false))
        assertEquals(2, pictureRequests())
    }

    @Test fun anOldListIsReadAgain() {
        repository.show(StashQuery())
        repository.show(StashQuery(albumId = "1"))
        now += 6 * 60_000L
        repository.show(StashQuery())
        assertEquals(3, pictureRequests())
    }

    @Test fun aDifferentServerKeepsNothing() {
        repository.show(StashQuery())
        repository.show(StashQuery(albumId = "1"))
        repository.remove()
        credential = StashCredential("http://other.test", "")
        repository.refresh()
        repository.show(StashQuery(albumId = "1"))
        repository.show(StashQuery())
        assertEquals(4, pictureRequests())
    }
}
