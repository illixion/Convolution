package com.illixion.convolution.data

import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** The Swift core, answering from a table. */
private class FakeCore : CoreTransport {
    val requests = mutableListOf<JsonObject>()
    val handlers = HashMap<String, suspend (JsonObject) -> JsonObject>()

    override suspend fun send(request: String): String {
        val json = Json.parseToJsonElement(request).jsonObject
        requests += json
        val body = try {
            handlers[json.text("operation")]?.invoke(json) ?: JsonObject(emptyMap())
        } catch (e: CoreException) {
            buildJsonObject { put("error", e.message); put("errorCode", e.code) }
        }
        return JsonObject(body + mapOf("protocolVersion" to JsonPrimitive(1), "requestID" to json.getValue("requestID")))
            .toString()
    }

    fun on(operation: String, reply: suspend (JsonObject) -> JsonObject) { handlers[operation] = reply }
    fun refuse(operation: String, code: String) = on(operation) { throw CoreException(code, "refused: $code") }
    fun sent(operation: String) = requests.filter { it.text("operation") == operation }
}

private fun JsonObject.text(key: String) = this[key]?.jsonPrimitive?.content.orEmpty()

private class MapStore : KeyValueStore {
    val values = LinkedHashMap<String, String>()
    override fun get(key: String) = values[key]
    override fun put(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    override fun keys() = values.keys.toSet()
}

private class FakeCredentials(var saved: Credential? = null) : CredentialStore {
    override fun load() = saved
    override fun save(credential: Credential) { saved = credential }
    override fun forget() { saved = null }
}

private class FakeTransfers : TransferGateway {
    val transfers = HashMap<Long, Transfer>()
    val removed = mutableListOf<Long>()
    private var next = 0L
    override fun enqueue(url: String, authorization: String, fileName: String, title: String): Long {
        transfers[++next] = Transfer(Transfer.State.Pending)
        return next
    }
    override fun query(id: Long) = transfers[id]
    override fun remove(id: Long) { removed += id; transfers.remove(id) }
}

private fun item(id: String, type: String = "Movie", name: String = id, extra: JsonObjectBuilder.() -> Unit = {}) =
    buildJsonObject { put("id", id); put("name", name); put("type", type); put("duration", 100.0); extra() }

private fun items(vararg ids: String, total: Int = ids.size, next: Int? = null) = buildJsonObject {
    putJsonArray("items") { ids.forEach { add(item(it)) } }
    put("totalCount", total)
    next?.let { put("nextStartIndex", it) }
}

private fun homeOf(vararg ids: String) = buildJsonObject {
    putJsonArray("shelves") {
        addJsonObject {
            put("id", "recent-movies"); put("title", "Recent")
            putJsonArray("items") { ids.forEach { add(item(it)) } }
        }
    }
}

private fun playbackReply(extra: JsonObjectBuilder.() -> Unit = {}) = buildJsonObject {
    put("url", "http://media.test/stream"); put("playSessionID", "session-1"); put("sourceID", "source-1")
    put("name", "Film"); put("playMethod", "DirectPlay"); put("quality", "original"); put("stereo", "Mono")
    put("position", 0.0); put("runtimeSeconds", 100.0)
    putJsonArray("subtitles") {
        addJsonObject { put("index", 2); put("name", "English"); put("language", "eng"); put("playable", true) }
    }
    extra()
}

@OptIn(ExperimentalCoroutinesApi::class)
class DataLayerTest {
    private val scheduler = TestCoroutineScheduler()
    private val scope = CoroutineScope(UnconfinedTestDispatcher(scheduler) + SupervisorJob())
    private val folder = File("build/test-offline/${System.nanoTime()}").apply { mkdirs() }
    private val core = FakeCore()
    private val credentials = FakeCredentials()
    private val prefs = MapStore()
    private val offlineValues = MapStore()
    private val transfers = FakeTransfers()
    private var accountsGone = 0

    @After fun tearDown() {
        scope.cancel()
        folder.deleteRecursively()
    }

    private val settings by lazy { SettingsRepository(prefs) }
    private val offline by lazy { OfflineLibrary(offlineValues, transfers, folder) }
    private val store by lazy {
        LibraryStore(JellyfinService(CoreClient(core)) { null }, credentials, settings, offline, "device-1", scope,
            { _, _ -> null }, { 5_000_000L }) { accountsGone++ }
    }

    private fun acceptLogin(user: String = "user-1", token: String = "token-1") {
        core.on("login") { buildJsonObject { put("userID", user); put("userName", "dev"); put("accessToken", token) } }
    }

    private fun signIn(server: String = "http://media.test") = store.signIn(server, "dev", "password", remember = true)

    private fun signedInAccess() = Access(Account("http://media.test", "user-1"), "auth")

    private fun download(id: String = "film"): OfflineRecord = offline.add(signedInAccess(),
        LibraryItem.from(item(id, name = "Film")), playbackReply {
            put("server", "http://media.test"); put("authorization", "secret"); put("userID", "user-1")
        }, null, DownloadTarget("http://media.test/file", "film.mkv"), 1_000)

    private fun finish(record: OfflineRecord): File {
        val file = File(folder, "${record.item.id}.mkv").apply { writeText("video") }
        transfers.transfers[record.downloadId] = Transfer(Transfer.State.Successful, 5, 5, path = file.path)
        return file
    }

    @Test fun aReplyMustCarryTheProtocolAndItsRequest() {
        assertEquals("protocol", code { decodeReply("{\"items\":[]}") })
        assertEquals("http_500", code { decodeReply("{\"protocolVersion\":1,\"error\":\"no\",\"errorCode\":\"http_500\"}") })
        assertEquals("bad_reply", code { decodeReply("{\"protocolVersion\":1,\"requestID\":\"a\"}", "b") })
        assertEquals("bad_reply", code { decodeReply("not json") })
    }

    private fun code(block: () -> Unit): String? = try { block(); null } catch (e: CoreException) { e.code }

    @Test fun aRefusedSignInChangesNothing() {
        acceptLogin()
        core.on("home") { homeOf("one") }
        signIn()
        val before = store.auth.value
        assertTrue(before is AuthState.SignedIn)

        core.refuse("login", "http_401")
        signIn("http://other.test")
        assertEquals(before, store.auth.value)
        assertEquals("token-1", credentials.saved?.token)
        assertEquals("one", store.library.value.home.shelves[0].items[0].id)
        assertEquals(Action.SignIn, (store.notice.value as Notice.Failed).action)
    }

    @Test fun signingOutForgetsTheAccount() {
        acceptLogin()
        core.on("home") { homeOf("one") }
        core.on("browse") { items("one", "two") }
        signIn()
        store.openCatalog(Catalog.Movies)
        store.signOut()
        assertEquals(LibraryState(), store.library.value)
        assertEquals(AuthState.SignedOut(), store.auth.value)
        assertNull(credentials.saved)
        assertNull(store.playRequest.value)
        assertEquals(1, accountsGone)
    }

    @Test fun repliesForAnAccountThatLeftAreDropped() {
        acceptLogin()
        val late = CompletableDeferred<JsonObject>()
        core.on("browse") { late.await() }
        signIn()
        store.openCatalog(Catalog.Movies)
        store.signOut()
        late.complete(items("stale"))
        assertEquals(LibraryState(), store.library.value)
    }

    @Test fun aNewOrderReloadsTheBrowsedCatalogFromTheStart() {
        acceptLogin()
        core.on("home") { homeOf() }
        core.on("browse") { items("one", "two") }
        signIn()
        store.openCatalog(Catalog.All)
        val first = core.sent("browse").single()
        assertEquals(listOf("Movie", "Series"), first.getValue("itemTypes").jsonArray.map { it.jsonPrimitive.content })
        assertEquals("SortName", first.text("sortBy"))
        assertNull(first["sortDescending"])

        store.sortCatalogs(CatalogSort.DateAdded)
        assertTrue(store.library.value.catalog(Catalog.All).items.isEmpty())
        store.openCatalog(Catalog.All)
        val second = core.sent("browse").last()
        assertEquals("DateCreated", second.text("sortBy"))
        assertEquals("true", second.text("sortDescending"))

        // The same order again asks for nothing.
        store.sortCatalogs(CatalogSort.DateAdded)
        store.openCatalog(Catalog.All)
        assertEquals(2, core.sent("browse").size)
        assertEquals(CatalogSort.DateAdded, store.library.value.sort)
    }

    @Test fun anOlderSearchNeverReplacesANewerOne() {
        acceptLogin()
        val slow = CompletableDeferred<JsonObject>()
        core.on("browse") { if (it.text("text") == "a") slow.await() else items("b-result") }
        signIn()
        store.search("a")
        store.search("b")
        slow.complete(items("a-result"))
        assertEquals("b", store.library.value.search.term)
        assertEquals(listOf("b-result"), store.library.value.search.results.items.map { it.id })
    }

    @Test fun anotherAccountStartsFromNothing() {
        acceptLogin()
        core.on("home") { homeOf("first") }
        core.on("browse") { items("first") }
        signIn()
        store.openCatalog(Catalog.Movies)
        acceptLogin("user-2", "token-2")
        core.on("home") { homeOf("second") }
        signIn("http://other.test")
        assertEquals(Account("http://other.test", "user-2", "dev"), (store.auth.value as AuthState.SignedIn).account)
        assertTrue(store.library.value.catalog(Catalog.Movies).items.isEmpty())
        assertEquals("second", store.library.value.home.shelves[0].items[0].id)
    }

    @Test fun anUnreachableServerKeepsTheAccountForLater() {
        credentials.saved = Credential("http://media.test", "user-1", "token-1")
        core.refuse("home", "network")
        store.start()
        assertTrue(store.auth.value is AuthState.Unreachable)
        core.on("home") { homeOf("one") }
        store.reconnect()
        assertTrue(store.auth.value is AuthState.SignedIn)
    }

    @Test fun aRefusedTokenEndsTheSessionButIsKept() {
        credentials.saved = Credential("http://media.test", "user-1", "token-1")
        core.refuse("home", "http_401")
        store.start()
        assertEquals("http_401", (store.auth.value as AuthState.SignedOut).error?.code)
        assertNotNull(credentials.saved)
    }

    @Test fun pagesAreAppendedWithoutRepeats() {
        acceptLogin()
        core.on("browse") {
            if (it.text("startIndex") == "0") items("1", "2", total = 3, next = 2) else items("2", "3", total = 3)
        }
        signIn()
        store.openCatalog(Catalog.Movies)
        assertTrue(store.library.value.catalog(Catalog.Movies).canLoadMore)
        store.loadMore(Catalog.Movies)
        val movies = store.library.value.catalog(Catalog.Movies)
        assertEquals(listOf("1", "2", "3"), movies.items.map { it.id })
        assertFalse(movies.canLoadMore)
    }

    @Test fun eachSeriesKeepsItsOwnPage() {
        acceptLogin()
        core.on("seasons") { request -> buildJsonObject {
            putJsonArray("items") { add(item("season-" + request.text("seriesID"), "Season")) }
        } }
        core.on("episodes") { items("episode-" + it.text("seriesID")) }
        signIn()
        store.openSeries(LibraryItem("a", "A", ItemType.Series))
        store.openSeries(LibraryItem("b", "B", ItemType.Series))
        assertEquals("episode-a", store.library.value.series.getValue("a").episodes.items[0].id)
        assertEquals("episode-b", store.library.value.series.getValue("b").episodes.items[0].id)
    }

    @Test fun aRefusedFavoriteIsPutBack() {
        acceptLogin()
        core.on("home") { homeOf("one") }
        core.refuse("state", "http_500")
        signIn()
        val one = store.library.value.find("one")!!
        store.setFavorite(one, true)
        assertFalse(store.library.value.find("one")!!.favorite)
        assertEquals(Action.Update, (store.notice.value as Notice.Failed).action)
        core.on("state") { JsonObject(emptyMap()) }
        store.setFavorite(one, true)
        assertTrue(store.library.value.find("one")!!.favorite)
    }

    @Test fun aTitleListedNowhereStillFollowsItsPage() {
        acceptLogin()
        core.on("item") { buildJsonObject { put("item", item("lone")) } }
        signIn()
        store.openDetail("lone")
        store.setFavorite(store.library.value.find("lone")!!, true)
        assertTrue(store.library.value.find("lone")!!.favorite)
    }

    @Test fun aChoiceForOnePlayIsNotRemembered() {
        acceptLogin()
        core.on("playback") { playbackReply() }
        signIn()
        store.play(LibraryItem("film", "Film", ItemType.Movie), quality = StreamQuality.Mbps4, rememberQuality = false)
        assertEquals("mbps4", core.sent("playback").single().text("quality"))
        assertEquals(StreamQuality.Auto, settings.current.quality)
        assertEquals(false, store.playRequest.value!!.json.getValue("autoQuality").jsonPrimitive.boolean)
    }

    @Test fun aTitlePageAsksForTheChosenTracksAndSuggestions() {
        acceptLogin()
        core.on("item") { buildJsonObject { put("item", item("film")) } }
        core.on("similar") { items("other") }
        signIn()
        store.openDetail("film", audioIndex = 4, burnSubtitleIndex = 5)
        val asked = core.sent("mediaInfo").single()
        assertEquals("4", asked.text("audioIndex"))
        assertEquals("5", asked.text("subtitleIndex"))
        assertEquals("film", core.sent("similar").single().text("itemID"))
        assertEquals("other", store.library.value.details.getValue("film").similar.single().id)
        // Marking a suggestion reaches it wherever it is listed.
        store.setFavorite(store.library.value.find("other")!!, true)
        assertTrue(store.library.value.details.getValue("film").similar.single().favorite)
    }

    @Test fun aCollectionAsksForNoFileFactsAndNoSuggestions() {
        acceptLogin()
        core.on("item") { buildJsonObject { put("item", item("box", "BoxSet")) } }
        signIn()
        store.openDetail("box")
        assertTrue(core.sent("mediaInfo").isEmpty())
        assertTrue(core.sent("similar").isEmpty())
    }

    @Test fun aPlanNamesItsSessionAndRemembersTheQuality() {
        acceptLogin()
        core.on("playback") { playbackReply() }
        signIn()
        store.play(LibraryItem("film", "Film", ItemType.Movie), quality = StreamQuality.Mbps10)
        val plan = store.playRequest.value!!
        assertEquals("film", plan.json.text("itemID"))
        assertTrue(plan.json.text("logicalID").isNotEmpty())
        assertEquals("mbps10", core.sent("playback").single().text("quality"))
        assertEquals(StreamQuality.Mbps10, SettingsRepository(prefs).current.quality)
        store.chooseSubtitle(plan, 2)
        assertEquals("eng", settings.current.subtitleLanguage)
        assertTrue(core.sent("login").single().text("authorization").contains("DeviceId=\"device-1\""))
    }

    @Test fun aBurnedSubtitleIsRememberedAsChosen() {
        acceptLogin()
        core.on("playback") { playbackReply {
            putJsonArray("subtitles") {
                addJsonObject { put("index", 3); put("language", "jpn"); put("burnIn", true) }
                addJsonObject { put("index", 4); put("language", "eng"); put("playable", true) }
            }
        } }
        signIn()
        store.play(LibraryItem("film", "Film", ItemType.Movie), subtitleIndex = 3)
        val plan = store.playRequest.value!!
        store.chooseSubtitle(plan, -1)
        assertEquals("jpn", settings.current.subtitleLanguage)
    }

    @Test fun aDownloadReportsWhatAndroidSays() {
        val record = download()
        assertEquals(DownloadStatus.Queued, offline.entries(null).single().status)
        transfers.transfers[record.downloadId] = Transfer(Transfer.State.Running, 1, 4)
        assertEquals(DownloadStatus.Running, offline.entries(null).single().status)
        transfers.transfers[record.downloadId] = Transfer(Transfer.State.Failed, reason = 1006)
        assertEquals(1006, offline.entries(null).single().reason)
        transfers.transfers.remove(record.downloadId)
        assertEquals(DownloadStatus.Failed, offline.entries(null).single().status)
        assertNull(offline.plan(null, "film", false, "l"))
        finish(record)
        assertEquals(DownloadStatus.Ready, offline.entries(null).single().status)
        // The file is what counts once it has arrived, not Android's memory of it.
        transfers.transfers.clear()
        assertEquals(DownloadStatus.Ready, offline.entries(null).single().status)
    }

    @Test fun aDownloadPlaysWithNoAccountAndNoNetwork() {
        val file = finish(download())
        assertFalse(offlineValues.values.values.single().contains("secret"))
        core.refuse("home", "network")
        store.start()
        assertEquals(DownloadStatus.Ready, store.downloads.value.single().status)
        store.play(store.downloads.value.single().item)
        val plan = store.playRequest.value!!
        assertTrue(plan.offline)
        assertTrue(plan.json.text("url").startsWith("file:"))
        assertTrue(plan.json.text("url").endsWith(file.name))
        assertEquals("", plan.json.text("authorization"))
        assertTrue(core.requests.isEmpty())
    }

    @Test fun finishingOfflineMarksItWatchedAndSyncsLater() = runBlocking {
        finish(download())
        val scopeKey = signedInAccess().scope
        assertEquals(40.0, offline.recordProgress(scopeKey, "film", 40.0, 100.0, false, 2_000)!!.positionSeconds, 0.0)
        assertEquals(40.0, offline.plan(scopeKey, "film", false, "l")!!.json.getValue("position").jsonPrimitive.double, 0.0)
        val done = offline.recordProgress(scopeKey, "film", 95.0, 0.0, false, 3_000)!!
        assertTrue(done.played)
        assertEquals(0.0, done.positionSeconds, 0.0)

        offline.sync(scopeKey) { _, _ -> throw CoreException("network", "away") }
        assertNotNull(offline.pending(scopeKey, "film"))
        val sent = mutableListOf<PendingProgress>()
        offline.sync(scopeKey) { _, progress -> sent += progress }
        assertEquals(listOf(PendingProgress(0.0, true, 3)), sent)
        assertNull(offline.pending(scopeKey, "film"))
    }

    @Test fun aPositionRecordedWhileSendingStaysForNextTime() = runBlocking {
        val scopeKey = signedInAccess().scope
        finish(download())
        offline.recordProgress(scopeKey, "film", 10.0, 100.0, false, 1_000)
        offline.sync(scopeKey) { _, _ -> offline.recordProgress(scopeKey, "film", 20.0, 100.0, false, 2_000) }
        assertEquals(20.0, offline.pending(scopeKey, "film")!!.seconds, 0.0)
    }

    @Test fun theFirstBuildsDownloadsAreAdopted() {
        val old = playbackReply { put("name", "Old film"); put("authorization", "") }
        offline.importLegacy("scope", mapOf("download_old" to 7L, "plan_old" to old.toString(),
            "offline_position_old" to 12_000L), 9_000)
        transfers.transfers[7] = Transfer(Transfer.State.Running)
        val entry = offline.entries("scope").single()
        assertEquals("Old film", entry.item.name)
        assertEquals(12.0, offline.pending("scope", "old")!!.seconds, 0.0)
    }

    @Test fun settingsSurviveARestartAndKeepTheOldKeys() {
        prefs.put("libraryQuality", "mbps4"); prefs.put("server", "http://old.test")
        val first = SettingsRepository(prefs)
        assertEquals(StreamQuality.Mbps4, first.current.quality)
        assertEquals("http://old.test", first.current.server)
        first.update { copy(stallPolicy = StallPolicy.Ask, subtitleSize = SubtitleSize.Large, slideshowSeconds = 9) }
        val second = SettingsRepository(prefs).current
        assertEquals(StallPolicy.Ask, second.stallPolicy)
        assertEquals(SubtitleSize.Large, second.subtitleSize)
        assertEquals(9, second.slideshowSeconds)
    }

    @Test fun capabilitiesComeFromTheDecoders() {
        val report = deviceCapabilities(listOf(
            DecoderInfo("video/hevc", hardware = true, profiles = listOf(1, 2), maxWidth = 8192, maxHeight = 4320),
            DecoderInfo("video/avc", hardware = false, maxWidth = 4096, maxHeight = 4096),
            DecoderInfo("audio/eac3", hardware = false, maxChannels = 6),
            DecoderInfo("video/dolby-vision", hardware = true, profiles = listOf(0x20, 0x100)),
        ), hdrDisplay = false)
        val video = report.getValue("video").jsonArray.map { it.jsonObject }
        assertEquals("10", video.first { it.text("codec") == "hevc" }.text("maxBitDepth"))
        assertEquals("1920", video.first { it.text("codec") == "h264" }.text("maxWidth"))
        val audio = report.getValue("audio").jsonArray.associate { it.jsonObject.text("codec") to it.jsonObject.text("maxChannels") }
        assertEquals(mapOf("eac3" to "6", "pcm" to "8"), audio)
        assertEquals(listOf("5", "8"), report.getValue("dolbyVision").jsonArray.map { it.jsonPrimitive.content })
        assertFalse(report.getValue("containers").toString().contains("m2ts"))
    }

    @Test fun aDolbyDigitalDecoderTakesFivePointOne() {
        val report = deviceCapabilities(listOf(
            DecoderInfo("audio/ac3", hardware = false),
            DecoderInfo("audio/eac3-joc", hardware = false, maxChannels = 2),
        ), hdrDisplay = false)
        val audio = report.getValue("audio").jsonArray.associate { it.jsonObject.text("codec") to it.jsonObject.text("maxChannels") }
        assertEquals(mapOf("ac3" to "6", "eac3" to "6", "pcm" to "8"), audio)
    }

    @Test fun aPlanSaysWhatEachLevelCosts() {
        val plan = playbackReply {
            put("itemID", "film")
            putJsonObject("streaming") { put("method", "directPlay"); put("substitutedAudio", 1) }
            putJsonArray("levels") {
                addJsonObject {
                    put("quality", "mbps4"); put("method", "videoTranscode")
                    putJsonArray("notes") { add("audio_lossy") }
                }
            }
        }
        val text = plan.toString()
        assertEquals(listOf(PlaybackNote.AudioLossy), predictedStream(text, "mbps4")?.notes)
        assertNull(predictedStream(text, "mbps10"))
        assertEquals(1, currentStream(text)?.substitutedAudio)
        NowPlaying.publish(text, 0.0, 1.0, false, false, 1f, -1, null, emptyList(), null, null)
        assertEquals(listOf(StreamQuality.of("mbps4")), NowPlaying.state.value!!.levels.map { it.quality })
        NowPlaying.clear()
    }

    @Test fun aPlanSaysWhichSoundCanBeAskedFor() {
        val plan = playbackReply {
            put("itemID", "film")
            put("audioFormat", "object")
            putJsonArray("audioFormats") {
                addJsonObject {
                    put("format", "automatic")
                    putJsonObject("audio") { put("index", 1); put("codec", "truehd"); put("channels", 8); put("bitrate", 4_600_000) }
                }
                addJsonObject { put("format", "object"); put("reason", "no_object_renderer") }
            }
            putJsonObject("streaming") {
                put("method", "videoTranscode"); put("audioFormatReason", "no_object_renderer")
                putJsonObject("video") {
                    put("codec", "hevc"); put("converted", true); put("targetWidth", 3840); put("targetHeight", 2160)
                    put("targetBitrate", 10_000_000); put("fallbackWidth", 1920); put("fallbackHeight", 1080)
                }
                putJsonArray("notes") { add("audio_format_unavailable"); add("video_may_downscale"); add("audio_network") }
            }
        }
        val text = plan.toString()
        val stream = currentStream(text)!!
        assertEquals(AudioFormatReason.NoObjectRenderer, stream.audioFormatReason)
        assertEquals(1080, stream.video?.fallbackHeight)
        assertEquals(listOf(PlaybackNote.AudioFormatUnavailable, PlaybackNote.VideoMayDownscale, PlaybackNote.AudioNetwork), stream.notes)
        NowPlaying.publish(text, 0.0, 1.0, false, false, 1f, -1, null, emptyList(), null, null)
        val shown = NowPlaying.state.value!!
        assertEquals(AudioFormat.ObjectAudio, shown.audioFormat)
        assertEquals(listOf(true, false), shown.audioFormats.map { it.available })
        assertEquals(4_600_000, shown.audioFormats.first().stream?.bitrate)
        NowPlaying.clear()

        prefs.put("audioFormat", "compressed")
        val settings = SettingsRepository(prefs)
        assertEquals(AudioFormat.Compressed, settings.current.audioFormat)
        settings.update { copy(audioFormat = AudioFormat.Surround) }
        assertEquals("surround", prefs.get("audioFormat"))
        assertEquals(AudioFormat.Automatic, AudioFormat.of("something newer"))
    }

    @Test fun errorsRecoverOnlyWithoutLoss() {
        assertEquals(PlaybackErrorKind.Container, playbackErrorKind(3001, false))
        assertEquals(PlaybackErrorKind.AudioDecoder, playbackErrorKind(4003, true))
        assertEquals(PlaybackErrorKind.VideoDecoder, playbackErrorKind(4003, false))
        assertEquals(Recovery.Remux, automaticRecovery(PlaybackErrorKind.Container, emptySet(), false))
        assertEquals(Recovery.None, automaticRecovery(PlaybackErrorKind.Container, setOf(Recovery.Remux), false))
        assertEquals(Recovery.ConvertAudio, automaticRecovery(PlaybackErrorKind.AudioDecoder, emptySet(), false))
        // Converting the picture costs quality, so it is always asked for.
        assertEquals(Recovery.None, automaticRecovery(PlaybackErrorKind.VideoDecoder, emptySet(), false))
        assertEquals(Recovery.None, automaticRecovery(PlaybackErrorKind.Container, emptySet(), true))
        val capped = StreamInfo(StreamMethod.VideoTranscode, reasons = listOf(ConversionReason.BitrateCap))
        assertEquals(Severity.Chosen, severity(capped, userCapped = true, steppedDown = false))
        assertEquals(Severity.Issue, severity(capped, userCapped = false, steppedDown = true))
        assertEquals(Severity.Normal, severity(StreamInfo(), userCapped = false, steppedDown = false))
    }

    @Test fun theLivePlayerIsASnapshotOfThePlan() {
        val plan = playbackReply {
            put("itemID", "film"); put("autoQuality", true)
            putJsonObject("streaming") {
                put("method", "audioTranscode")
                putJsonArray("reasons") { add("audio_codec") }
                putJsonObject("audio") {
                    put("index", 1); put("codec", "dts"); put("profile", "DTS-HD MA"); put("channels", 6)
                    put("converted", true); put("targetCodec", "flac")
                }
            }
        }
        NowPlaying.publish(plan.toString(), 5.0, 100.0, false, false, 1f, -1, null, emptyList(), null, null)
        val now = NowPlaying.state.value!!
        assertEquals("film", now.itemId)
        assertEquals(StreamMethod.AudioTranscode, now.stream.method)
        assertEquals("DTS-HD MA 6ch → FLAC 6ch", now.stream.conversions())
        assertTrue(now.ai3d is AI3DState.Unavailable)
        NowPlaying.clear()
        assertNull(NowPlaying.state.value)
    }

    @Test fun aStashServerIsOnlySavedWhenItAnswers() {
        var saved: StashCredential? = null
        val repository = StashRepository(CoreClient(core), object : StashCredentialStore {
            override fun load() = saved
            override fun save(credential: StashCredential) { saved = credential }
            override fun forget() { saved = null }
        }, scope)
        core.refuse("stashTest", "network")
        repository.connect("http://stash.test", "")
        assertNull(saved)
        assertEquals("network", repository.stash.value.connectError?.code)
        core.on("stashTest") { JsonObject(emptyMap()) }
        core.on("stashPictures") { request -> buildJsonObject {
            put("count", 2)
            putJsonArray("items") { addJsonObject { put("id", "p" + request.text("page")); put("title", "Picture") } }
        } }
        repository.connect("http://stash.test", "")
        assertEquals("http://stash.test", saved?.server)
        repository.loadMorePictures()
        repository.loadMorePictures()
        assertEquals(listOf("p1", "p2"), repository.stash.value.pictures.items.map { it.id })
        assertFalse(repository.stash.value.pictures.canLoadMore)
    }
}
