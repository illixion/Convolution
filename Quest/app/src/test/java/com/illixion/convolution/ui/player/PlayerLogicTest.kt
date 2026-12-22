package com.illixion.convolution.ui.player

import com.illixion.convolution.data.AudioStreamInfo
import com.illixion.convolution.data.Chapter
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LevelPlan
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.PlaybackInfoDisplay
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.QualityEvent
import com.illixion.convolution.data.QualityReason
import com.illixion.convolution.data.Severity
import com.illixion.convolution.data.StreamInfo
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleTrack
import com.illixion.convolution.data.VideoStreamInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerLogicTest {
    private val chapters = listOf(Chapter("One", 0.0), Chapter("Two", 100.0), Chapter("Three", 200.0))

    @Test
    fun previousRestartsTheChapterThenStepsBack() {
        assertEquals(100.0, previousTarget(150.0, chapters), 0.0)
        assertEquals(0.0, previousTarget(101.0, chapters), 0.0)
        assertEquals(0.0, previousTarget(50.0, chapters), 0.0)
        assertEquals(0.0, previousTarget(50.0, emptyList()), 0.0)
    }

    @Test
    fun nextChapterEndsAtTheLast() {
        assertEquals(100.0, nextChapterStart(50.0, chapters)!!, 0.0)
        assertEquals(200.0, nextChapterStart(100.0, chapters)!!, 0.0)
        assertNull(nextChapterStart(250.0, chapters))
        assertNull(nextChapterStart(5.0, emptyList()))
    }

    private fun episode(id: String) = LibraryItem(id = id, name = id, type = ItemType.Episode)

    @Test
    fun episodeAfterFollowsTheSeasonList() {
        val season = listOf(episode("a"), episode("b"))
        assertEquals("b", episodeAfter(episode("a"), season)?.id)
        assertNull(episodeAfter(episode("b"), season))
        assertNull(episodeAfter(episode("z"), season))
    }

    @Test
    fun upNextComesWithTheCreditsOrTheLastSeconds() {
        assertTrue(upNextDue("outro", 10.0, 600.0))
        assertTrue(upNextDue(null, 585.0, 600.0))
        assertFalse(upNextDue("intro", 100.0, 600.0))
        // A short clip is not all "about to end".
        assertFalse(upNextDue(null, 20.0, 30.0))
        assertTrue(atEnd(599.5, 600.0))
        assertFalse(atEnd(0.0, 0.0))
    }

    @Test
    fun controlsStayWhileSomethingWaits() {
        assertFalse(controlsStay(true, paused = false, panelOpen = false, failed = false, opening = false))
        assertTrue(controlsStay(true, paused = true, panelOpen = false, failed = false, opening = false))
        assertTrue(controlsStay(true, paused = false, panelOpen = true, failed = false, opening = false))
        assertTrue(controlsStay(true, paused = false, panelOpen = false, failed = true, opening = false))
        assertTrue(controlsStay(false, paused = false, panelOpen = false, failed = false, opening = false))
    }

    @Test
    fun onlyAnAutomaticStepIsNamedOnTheButton() {
        assertEquals("1080p 20", stepSuffix(true, StreamQuality.Mbps20))
        assertNull(stepSuffix(true, StreamQuality.Original))
        assertNull(stepSuffix(false, StreamQuality.Mbps20))
    }

    @Test
    fun chipFollowsThePlaybackInfoSetting() {
        val direct = emptyList<PlaybackNote>()
        fun shown(display: PlaybackInfoDisplay, severity: Severity = Severity.Normal,
                  method: StreamMethod = StreamMethod.DirectPlay, notes: List<PlaybackNote> = direct) =
            showChip(display, severity, method, notes)
        assertTrue(shown(PlaybackInfoDisplay.Always))
        assertFalse(shown(PlaybackInfoDisplay.Never, Severity.Issue))
        assertFalse(shown(PlaybackInfoDisplay.WhenOff))
        assertTrue(shown(PlaybackInfoDisplay.WhenOff, method = StreamMethod.VideoTranscode))
        assertTrue(shown(PlaybackInfoDisplay.WhenOff, notes = listOf(PlaybackNote.HdrOnSdrDisplay)))
        assertTrue(shown(PlaybackInfoDisplay.WhenOff, severity = Severity.Issue))
    }

    private fun level(stream: StreamInfo) = LevelPlan(StreamQuality.Mbps10, stream)

    @Test
    fun aLevelThatConvertsSaysWhatIsLost() {
        val cost = levelCost(level(StreamInfo(
            method = StreamMethod.VideoTranscode,
            notes = listOf(PlaybackNote.HdrConvertedToSdr, PlaybackNote.ObjectAudioNotRendered,
                PlaybackNote.AudioDownmixed),
            video = VideoStreamInfo("hevc", 3840, 2160, 10, "HDR10", converted = true, targetCodec = "h264",
                targetWidth = 1920, targetHeight = 1080),
            audio = AudioStreamInfo(1, "eac3", "", 8, converted = true, targetCodec = "aac", targetChannels = 6),
        )))
        assertEquals(StreamMethod.VideoTranscode, cost.method)
        assertEquals("h264", cost.videoCodec)
        assertEquals(1080, cost.height)
        assertEquals("aac", cost.audioCodec)
        assertEquals(6, cost.audioChannels)
        assertTrue(cost.hdrLost && cost.objectsLost && cost.downmixed)
    }

    @Test
    fun copiedObjectAudioIsNotCountedAsLostByALevel() {
        val cost = levelCost(level(StreamInfo(
            method = StreamMethod.Remux,
            notes = listOf(PlaybackNote.ObjectAudioNotRendered),
            audio = AudioStreamInfo(1, "eac3", "", 6, converted = false),
        )))
        assertFalse(cost.objectsLost)
    }

    private fun sub(index: Int, language: String, playable: Boolean, burnIn: Boolean = false) =
        SubtitleTrack(index = index, name = language, language = language, forced = false, playable = playable,
            burnIn = burnIn)

    @Test
    fun unplayableSubtitlesStayListedWithAReason() {
        val rows = subtitleRows(listOf(sub(1, "en", true), sub(2, "de", false), sub(3, "fr", false, burnIn = true)),
            selected = 1, offline = true)
        assertEquals(listOf(null, SubtitleBlock.PictureTrack, SubtitleBlock.NeedsServer), rows.map { it.blocked })
        assertTrue(rows.first().selected)
    }

    @Test
    fun theNextEpisodeKeepsTheSubtitleLanguage() {
        val current = listOf(sub(1, "en", true), sub(2, "de", true))
        val next = listOf(sub(5, "de", true), sub(6, "en", true))
        assertEquals(6, carriedSubtitle(current, 1, next))
        assertEquals(-1, carriedSubtitle(current, -1, next))
        assertEquals(-1, carriedSubtitle(current, 2, listOf(sub(7, "en", true))))
    }

    @Test
    fun serverTrackNamesLoseTheirTrademarks() {
        assertEquals("TrueHD + object audio - 7.1 - Default", plainName("Dolby TrueHD + Dolby Atmos - 7.1 - Default"))
        assertEquals("E-AC-3 + object audio - 5.1", plainName("Dolby Digital Plus + Dolby Atmos - 5.1"))
        assertEquals("AC-3 5.1", plainName("Dolby Digital 5.1"))
        assertEquals("DTS-HD MA 5.1", plainName("DTS-HD MA 5.1"))
    }

    @Test
    fun onlyAForcedLevelStillPlayingIsCalledAStall() {
        val forced = QualityEvent(StreamQuality.Auto, StreamQuality.Mbps40, QualityReason.Stalled, applied = true, atMillis = 1)
        assertTrue(steppedByStall(listOf(forced), StreamQuality.Mbps40))
        assertFalse(steppedByStall(listOf(forced), StreamQuality.Original))
        assertFalse(steppedByStall(listOf(forced.copy(applied = false)), StreamQuality.Mbps40))
        assertFalse(steppedByStall(emptyList(), StreamQuality.Mbps40))
    }
}
