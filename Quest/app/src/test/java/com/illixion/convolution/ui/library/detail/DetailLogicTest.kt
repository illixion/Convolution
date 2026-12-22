package com.illixion.convolution.ui.library.detail

import com.illixion.convolution.data.AudioFormat
import com.illixion.convolution.data.AudioStreamInfo
import com.illixion.convolution.data.AudioTrack
import com.illixion.convolution.data.DownloadEntry
import com.illixion.convolution.data.DownloadStatus
import com.illixion.convolution.data.ItemType
import com.illixion.convolution.data.LevelPlan
import com.illixion.convolution.data.LibraryItem
import com.illixion.convolution.data.MediaInfo
import com.illixion.convolution.data.PagedList
import com.illixion.convolution.data.PlaybackNote
import com.illixion.convolution.data.SeriesState
import com.illixion.convolution.data.SourceVideo
import com.illixion.convolution.data.StreamInfo
import com.illixion.convolution.data.StreamMethod
import com.illixion.convolution.data.StreamQuality
import com.illixion.convolution.data.SubtitleTrack
import com.illixion.convolution.data.VideoStreamInfo
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DetailLogicTest {
    private val english = SubtitleTrack(2, "English - SUBRIP", "eng", forced = false, playable = true,
        burnIn = false, codec = "subrip")
    private val forced = SubtitleTrack(3, "Forced", "eng", forced = true, playable = true, burnIn = false,
        codec = "subrip")
    private val pictures = SubtitleTrack(4, "PGS", "fre", forced = false, playable = false, burnIn = true,
        codec = "pgssub")

    private val objects = AudioTrack(1, "TrueHD Atmos", "eng", "truehd", "", 8, true, true, 0, "DolbyAtmos",
        "7.1", 48000, 0)
    private val stereo = AudioTrack(5, "AAC", "eng", "aac", "", 2, false, true, 1, null, "stereo", 48000, 128_000)

    private fun info(
        audio: List<AudioTrack> = listOf(objects, stereo),
        subtitles: List<SubtitleTrack> = listOf(english, forced, pictures),
        video: SourceVideo = SourceVideo("hevc", "Main 10", 3840, 2160, 10, 23.976, "DOVIWithHDR10", 8, "Mono", 0),
        stream: StreamInfo = StreamInfo(),
        levels: List<LevelPlan> = emptyList(),
        spatial: Boolean = false,
    ) = MediaInfo("film", "mkv", 24_000_000, 4_200_000_000, 600.0, video, audio, audio.firstOrNull()?.index,
        subtitles, emptyList(), stream, levels, spatial)

    @Test fun subtitlesArePreselectedFromTheLanguageSettingAndNeverAPictureTrack() {
        val tracks = listOf(english, forced, pictures)
        assertEquals(2, selectedSubtitle(tracks, "eng", null))
        assertEquals("No language means forced tracks only", 3, selectedSubtitle(tracks, "", null))
        assertEquals("Off", -1, selectedSubtitle(tracks, "off", null))
        assertEquals("A picture track isn't drawn here", -1, selectedSubtitle(listOf(pictures), "fre", null))
        assertEquals("A choice on the page wins", -1, selectedSubtitle(tracks, "eng", -1))
    }

    @Test fun burningInIsAskedForAsAStreamNotAsAnOverlay() {
        val choice = detailPlayChoice(DetailChoices(subtitleIndex = 4), info(), "eng")
        assertEquals(4, choice.burnSubtitleIndex)
        assertEquals(-1, choice.subtitleIndex)
    }

    @Test fun aPlainPressAsksForNothingAboutTheStreamAndKeepsTheSettings() {
        val choice = detailPlayChoice(DetailChoices(), info(), "eng")
        assertNull(choice.quality)
        assertNull(choice.audioIndex)
        assertNull(choice.burnSubtitleIndex)
        assertEquals(2, choice.subtitleIndex)
        assertFalse(choice.remember)
        assertFalse(choice.startOver)
    }

    @Test fun withNoFactsAboutTheFileThePlayerAsks() {
        val choice = detailPlayChoice(DetailChoices(), null, "eng", startOver = true)
        assertNull(choice.subtitleIndex)
        assertTrue(choice.startOver)
    }

    @Test fun aDownloadedCopyPlaysOnlyWhenNothingAboutTheStreamChanged() {
        val ready = DownloadEntry("s", LibraryItem("film", "Film", ItemType.Movie), DownloadStatus.Ready)
        assertTrue(playsFromDownload(ready, DetailChoices(subtitleIndex = 2), null))
        assertFalse(playsFromDownload(ready, DetailChoices(quality = StreamQuality.Mbps10), null))
        assertFalse(playsFromDownload(ready, DetailChoices(audioIndex = 5), null))
        assertFalse(playsFromDownload(ready, DetailChoices(), 4))
        assertFalse(playsFromDownload(ready.copy(status = DownloadStatus.Running), DetailChoices(), null))
    }

    @Test fun aSoundFormatChosenOnThePageGoesToPlayAndSkipsTheCopy() {
        val choices = DetailChoices(audioFormat = AudioFormat.Lossless)
        assertEquals(AudioFormat.Lossless, detailPlayChoice(choices, info(), "eng").audioFormat)
        assertNull(detailPlayChoice(DetailChoices(), info(), "eng").audioFormat)
        val ready = DownloadEntry("s", LibraryItem("film", "Film", ItemType.Movie), DownloadStatus.Ready)
        assertFalse(playsFromDownload(ready, choices, null))
    }

    @Test fun dolbyVisionSaysWhichPlainPictureItAlsoCarries() {
        assertEquals("DV 8.1", rangeLabel("DOVIWithHDR10", 8))
        assertEquals("DV 8.2", rangeLabel("DOVIWithSDR", 8))
        assertEquals("DV 8.4", rangeLabel("DOVIWithHLG", 8))
        assertEquals("DV 5", rangeLabel("DOVI", 5))
        assertEquals("HDR10+", rangeLabel("HDR10Plus", null))
        assertEquals("HLG", rangeLabel("HLG", null))
        assertEquals("", rangeLabel("SDR", null))
    }

    @Test fun noTrademarkReachesTheScreen() {
        assertEquals("TrueHD", audioCodecLabel("truehd", "Dolby TrueHD + Dolby Atmos"))
        assertEquals("DTS-HD MA", audioCodecLabel("dts", "DTS-HD MA"))
        assertEquals("DTS", audioCodecLabel("dts", "DTS"))
        assertEquals("HEVC Main 10", videoCodecLabel("hevc", "Main 10"))
        assertEquals("HEVC", videoCodecLabel("hevc", "Dolby Vision Profile 8"))
        assertNull(plainText("English - Dolby Digital"))
        assertNull(plainText("Atmos mix"))
        assertEquals("English", trackName("eng", "Surround Atmos", "Track 1", Locale.ENGLISH))
    }

    @Test fun tracksAreNamedByLanguageAndTheFilesOwnTitle() {
        assertEquals("English · Commentary", trackName("eng", "Commentary", "Track 1", Locale.ENGLISH))
        assertEquals("French", languageName("fre", Locale.ENGLISH))
        assertEquals("German", languageName("deu", Locale.ENGLISH))
        assertEquals("German", languageName("ger", Locale.ENGLISH))
        assertNull(languageName("und", Locale.ENGLISH))
        assertEquals("Track 3", trackName("", "", "Track 3", Locale.ENGLISH))
        assertEquals("English", trackName("eng", "english", "Track 1", Locale.ENGLISH))
    }

    @Test fun badgesDescribeTheFileWithoutClaimingWhatTheHeadsetDoes() {
        val item = LibraryItem("film", "Film", ItemType.Movie, stereo = "HalfSideBySide")
        assertEquals(listOf(DetailBadge.Fact("4K"), DetailBadge.Fact("DV 8.1"), DetailBadge.ThreeD,
            DetailBadge.Fact("7.1"), DetailBadge.ObjectAudio, DetailBadge.Fact("HEVC")), detailBadges(item, info()))
        assertEquals("The chosen track's surround", listOf(DetailBadge.Fact("4K"), DetailBadge.Fact("DV 8.1"),
            DetailBadge.ThreeD, DetailBadge.ObjectAudio, DetailBadge.Fact("HEVC")),
            detailBadges(item, info(), chosenAudio = 5))
        assertEquals(emptyList<DetailBadge>(), detailBadges(LibraryItem("x", "X", ItemType.Movie), null))
    }

    @Test fun onlyPackedStereoPlaysInTheHeadsetsTwoEyes() {
        assertTrue(playsInStereo(LibraryItem("a", "A", ItemType.Movie, stereo = "FullTopAndBottom"), null))
        val mvc = LibraryItem("b", "B", ItemType.Movie, stereo = "MVC")
        assertFalse(playsInStereo(mvc, null))
        assertTrue(isStereo(mvc, null))
        assertTrue(playsInStereo(LibraryItem("c", "C", ItemType.Movie), info(spatial = true)))
        assertFalse(playsInStereo(LibraryItem("d", "D", ItemType.Movie), info()))
    }

    @Test fun thePlayLineFollowsTheChosenQualityAndNeverSaysObjectAudioPlays() {
        val converted = StreamInfo(StreamMethod.VideoTranscode,
            notes = listOf(PlaybackNote.HdrConvertedToSdr),
            video = VideoStreamInfo("hevc", 3840, 2160, 10, "DOVIWithHDR10", true, "h264", 1920, 1080),
            audio = AudioStreamInfo(1, "truehd", "", 8, true, "aac", 6))
        val direct = StreamInfo(StreamMethod.DirectPlay, notes = listOf(PlaybackNote.HdrOnSdrDisplay))
        val levels = listOf(LevelPlan(StreamQuality.Original, direct), LevelPlan(StreamQuality.Mbps10, converted))
        val facts = info(levels = levels, stream = direct)

        val capped = playsAs(facts, StreamQuality.Mbps10, downloaded = false, chosenAudio = null)
        assertEquals(StreamMethod.VideoTranscode, capped.method)
        assertEquals("H.264 1080p", capped.picture)
        assertEquals(RangeShown.ConvertedToSdr, capped.rangeShown)
        assertEquals(6, capped.channels)

        val asIs = playsAs(facts, StreamQuality.Original, downloaded = false, chosenAudio = null)
        assertEquals("HEVC Main 10", asIs.picture)
        assertEquals(RangeShown.OnSdrDisplay, asIs.rangeShown)
        assertEquals("7.1", asIs.layout)

        val copy = playsAs(facts, StreamQuality.Mbps10, downloaded = true, chosenAudio = null)
        assertTrue(copy.downloaded)
        assertEquals("HEVC Main 10", copy.picture)
        assertEquals(RangeShown.OnSdrDisplay, copy.rangeShown)
    }

    @Test fun everyQualityThatConvertsSaysWhatItLoses() {
        val converted = StreamInfo(StreamMethod.VideoTranscode, notes = listOf(PlaybackNote.HdrConvertedToSdr),
            video = VideoStreamInfo("hevc", 3840, 2160, 10, "HDR10", true, "h264", 1280, 720),
            audio = AudioStreamInfo(1, "truehd", "", 8, true, "aac", 6))
        val cost = qualityCost(converted, objects)
        assertEquals("H.264", cost.videoCodec)
        assertEquals("AAC", cost.audioCodec)
        assertTrue(cost.losesHdr)
        assertTrue(cost.losesObjects)
        assertFalse(qualityCost(converted, stereo).losesObjects)
        val remux = qualityCost(StreamInfo(StreamMethod.Remux), objects)
        assertNull(remux.videoCodec)
        assertFalse(remux.losesObjects)
    }

    @Test fun channelLayoutsReadAsPeopleSayThem() {
        assertEquals("5.1", surroundLabel("5.1(side)", 6))
        assertEquals("7.1", surroundLabel("", 8))
        assertEquals("", surroundLabel("stereo", 2))
        assertEquals("Mono and stereo go by count, in the reader's words", "", layoutName("mono", 1))
        assertEquals("5.1", layoutName("5.1(side)", 6))
    }

    @Test fun fileFactsRead() {
        assertEquals("MP4", containerText("mov,mp4,m4a,3gp,3g2,mj2"))
        assertEquals("MKV", containerText("mkv"))
        assertEquals("24.0 Mbps", bitrateText(24_000_000))
        assertEquals("640 kbps", bitrateText(640_000))
        assertEquals("", bitrateText(0))
        assertEquals("4.2 GB", sizeText(4_200_000_000))
        assertEquals("PGS", subtitleCodecLabel("PGSSUB"))
        assertEquals("VobSub", subtitleCodecLabel("dvdsub"))
    }

    @Test fun theSeriesPlaysUpNextElseTheFirstUnwatched() {
        fun episode(id: String, played: Boolean = false) = LibraryItem(id, id, ItemType.Episode, played = played)
        val series = LibraryItem("s", "Show", ItemType.Series)
        val episodes = PagedList(listOf(episode("e1", true), episode("e2"), episode("e3")))
        assertEquals("e3", seriesPlayTarget(SeriesState(series, episodes = episodes, nextUp = episode("e3")))?.id)
        assertEquals("e2", seriesPlayTarget(SeriesState(series, episodes = episodes))?.id)
        assertNull(seriesPlayTarget(SeriesState(series)))
        assertEquals(2, upNextIndex(episodes.items, episode("e3")))
        assertNull("Already near the top", upNextIndex(episodes.items, episode("e2")))
        assertNull(upNextIndex(episodes.items, episode("other")))
    }
}
