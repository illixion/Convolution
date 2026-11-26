import Foundation
import RAVEWatch
import Testing
@testable import HypnosWatch

@Suite("HypnosWatch")
struct HypnosWatchTests {
    @Test("All expected watch tabs are present with unique accessibility IDs")
    func watchTabsCoverage() {
        let tabs = WatchTab.allCases
        #expect(tabs.contains(.pictures))
        #expect(tabs.contains(.videos))
        #expect(tabs.contains(.albums))
        #expect(tabs.contains(.library))
        #expect(tabs.contains(.filters))
        #expect(tabs.contains(.settings))
        let ids = Set(tabs.map(\.accessibilityIdentifier))
        #expect(ids.count == tabs.count)
    }

    @Test("WatchConnectivity context sync populates Stash, Jellyfin, and Now Playing")
    @MainActor
    func watchContextSync() {
        let model = HypnosWatchModel()
        let np = RAVEWatchNowPlaying(
            itemId: "song-1",
            title: "Resonance",
            subtitle: "HOME",
            position: 30,
            duration: 212,
            rate: 1.0
        )
        model.applyWatchContext([
            "hypnos.stashServerURL": "http://127.0.0.1:9998",
            "hypnos.stashAPIKey": "test-key",
            "hypnos.jellyfinServerURL": "http://127.0.0.1:8096",
            "hypnos.jellyfinAccessToken": "jf-token",
            "hypnos.jellyfinUserId": "user-123",
            "hypnos.nowPlaying": np.toDictionary(),
        ])

        #expect(model.hasStashServer)
        #expect(model.hasJellyfinServer)
        #expect(model.stashServerURL == "http://127.0.0.1:9998")
        #expect(model.jellyfinUserId == "user-123")
        #expect(model.musicPlayer.phoneNowPlaying?.title == "Resonance")
        #expect(model.musicPlayer.phoneNowPlaying?.subtitle == "HOME")
    }

    @Test("RAVESearch fuzzy index filters Jellyfin music tracks with typo tolerance")
    @MainActor
    func musicFuzzySearch() {
        let model = HypnosWatchModel()
        let tracks = [
            WatchMusicTrack(
                id: "1",
                title: "Midnight City",
                artist: "M83",
                album: "Hurry Up, We're Dreaming",
                duration: 243,
                streamURL: URL(string: "http://127.0.0.1:8096/Audio/1/universal")!,
                artworkURL: nil
            ),
            WatchMusicTrack(
                id: "2",
                title: "Nightcall",
                artist: "Kavinsky",
                album: "OutRun",
                duration: 258,
                streamURL: URL(string: "http://127.0.0.1:8096/Audio/2/universal")!,
                artworkURL: nil
            ),
        ]
        model.musicTracks = tracks
        model.rebuildMusicIndex(for: tracks)

        model.musicSearchQuery = "Midnght" // 1-char typo
        #expect(model.filteredMusicTracks.map(\.id) == ["1"])

        model.musicSearchQuery = "Kavinsky"
        #expect(model.filteredMusicTracks.map(\.id) == ["2"])
    }

    @Test("Jellyfin client builds valid audio and HLS video stream URLs")
    func jellyfinStreamURLs() async {
        let client = WatchJellyfinClient()
        let root = URL(string: "http://127.0.0.1:8096")!
        let audio = await client.audioStreamURL(root: root, itemId: "item-1", userId: "u1", accessToken: "tok")
        let video = await client.videoStreamURL(root: root, itemId: "vid-1", accessToken: "tok")

        #expect(audio?.absoluteString.contains("/Audio/item-1/universal") == true)
        #expect(audio?.absoluteString.contains("api_key=tok") == true)
        #expect(video?.absoluteString.contains("/Videos/vid-1/master.m3u8") == true)
        #expect(video?.absoluteString.contains("VideoCodec=h264,hevc") == true)
    }

    #if HYPNOS_YOUTUBE
    @Test("YouTube video ID extraction handles full URLs, short URLs, and raw IDs")
    func youtubeIdExtraction() {
        #expect(HypnosWatchModel.extractYouTubeVideoId(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ") == "dQw4w9WgXcQ")
        #expect(HypnosWatchModel.extractYouTubeVideoId(from: "https://youtu.be/dQw4w9WgXcQ") == "dQw4w9WgXcQ")
        #expect(HypnosWatchModel.extractYouTubeVideoId(from: "dQw4w9WgXcQ") == "dQw4w9WgXcQ")
    }
    #endif
}
