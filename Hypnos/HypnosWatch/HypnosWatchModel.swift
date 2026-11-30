import Foundation
import Observation
import RAVESearch
import RAVEWatch

@Observable
@MainActor
final class HypnosWatchModel {
    // MARK: - Server Configuration

    var stashServerURL: String {
        didSet { UserDefaults.standard.set(stashServerURL, forKey: "hypnos.watch.stashServerURL") }
    }
    var stashAPIKey: String {
        didSet { UserDefaults.standard.set(stashAPIKey, forKey: "hypnos.watch.stashAPIKey") }
    }
    var jellyfinServerURL: String {
        didSet { UserDefaults.standard.set(jellyfinServerURL, forKey: "hypnos.watch.jellyfinServerURL") }
    }
    var jellyfinAccessToken: String {
        didSet { UserDefaults.standard.set(jellyfinAccessToken, forKey: "hypnos.watch.jellyfinAccessToken") }
    }
    var jellyfinUserId: String {
        didSet { UserDefaults.standard.set(jellyfinUserId, forKey: "hypnos.watch.jellyfinUserId") }
    }

    // MARK: - Navigation & Filter State

    var selectedTab: WatchTab = .pictures
    var favoritesOnly: Bool = true
    var minRating100: Int = 80
    var selectedAlbumId: String?
    var musicSearchQuery: String = ""

    // MARK: - Loaded Content

    var photos: [WatchPhoto] = []
    var videos: [WatchVideo] = []
    var albums: [WatchAlbum] = []
    var musicTracks: [WatchMusicTrack] = []
    var libraryVideos: [WatchVideo] = []
    #if HYPNOS_YOUTUBE
    var youtubeQuery: String = ""
    var youtubeDirectVideoId: String = ""
    var youtubeResolvedURL: URL?
    var youtubeError: String?
    #endif

    var isLoadingPhotos = false
    var isLoadingVideos = false
    var isLoadingAlbums = false
    var isLoadingLibrary = false
    var statusMessage: String?
    var isPhoneReachable = false

    let musicPlayer = WatchMusicPlayer()
    private let stashClient = WatchStashClient()
    private let jellyfinClient = WatchJellyfinClient()
    #if HYPNOS_YOUTUBE
    private let youtubeClient = WatchYouTubeClient()
    #endif

    private var musicIndex: RAVEFuzzyIndex<String>?

    init() {
        let defaults = UserDefaults.standard
        self.stashServerURL = defaults.string(forKey: "hypnos.watch.stashServerURL") ?? ""
        self.stashAPIKey = defaults.string(forKey: "hypnos.watch.stashAPIKey") ?? ""
        self.jellyfinServerURL = defaults.string(forKey: "hypnos.watch.jellyfinServerURL") ?? ""
        self.jellyfinAccessToken = defaults.string(forKey: "hypnos.watch.jellyfinAccessToken") ?? ""
        self.jellyfinUserId = defaults.string(forKey: "hypnos.watch.jellyfinUserId") ?? ""

        applyLaunchArguments()
        startWatchConnectivity()
    }

    var hasStashServer: Bool { !stashServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasJellyfinServer: Bool {
        !jellyfinServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !jellyfinUserId.isEmpty
    }

    /// Filtered music tracks using `RAVESearch`'s `RAVEFuzzyIndex` (shared with iOS Hypnos & Worldcast).
    var filteredMusicTracks: [WatchMusicTrack] {
        let q = musicSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let index = musicIndex else { return musicTracks }
        let byId = Dictionary(uniqueKeysWithValues: musicTracks.map { ($0.id, $0) })
        return index.search(q, limit: 50).compactMap { byId[$0.id] }
    }

    var favoritePhotos: [WatchPhoto] {
        photos.filter(\.isFavorite)
    }

    // MARK: - WatchConnectivity

    private func startWatchConnectivity() {
        let session = RAVEWatchSession.shared
        isPhoneReachable = session.isReachable
        session.onReachabilityChanged = { [weak self] reachable in
            self?.isPhoneReachable = reachable
        }
        session.onContextReceived = { [weak self] context in
            self?.applyWatchContext(context)
        }
        session.start()
    }

    func applyWatchContext(_ context: [String: Any]) {
        if let url = context["hypnos.stashServerURL"] as? String {
            stashServerURL = url
        }
        if let key = context["hypnos.stashAPIKey"] as? String {
            stashAPIKey = key
        }
        if let url = context["hypnos.jellyfinServerURL"] as? String {
            jellyfinServerURL = url
        }
        if let token = context["hypnos.jellyfinAccessToken"] as? String {
            jellyfinAccessToken = token
        }
        if let uid = context["hypnos.jellyfinUserId"] as? String {
            jellyfinUserId = uid
        }
        if let npDict = context["hypnos.nowPlaying"] as? [String: Any] {
            musicPlayer.updatePhoneNowPlaying(RAVEWatchNowPlaying(dictionary: npDict))
        } else if context.keys.contains("hypnos.nowPlaying") {
            musicPlayer.updatePhoneNowPlaying(nil)
        }
    }

    // MARK: - Data Loading

    func loadPhotos() async {
        guard hasStashServer else { return }
        isLoadingPhotos = true
        defer { isLoadingPhotos = false }
        do {
            photos = try await stashClient.fetchImages(
                baseURL: stashServerURL,
                apiKey: stashAPIKey,
                favoritesOnly: favoritesOnly,
                minRating100: favoritesOnly ? minRating100 : nil,
                galleryId: selectedAlbumId
            )
            statusMessage = nil
        } catch {
            statusMessage = String(localized: "Photos: \(error.localizedDescription)", comment: "Prefix an error with the name of the tab.")
        }
    }

    func toggleFavorite(for photo: WatchPhoto) async {
        let newRating: Int? = photo.isFavorite ? nil : 100
        if let idx = photos.firstIndex(where: { $0.id == photo.id }) {
            photos[idx].rating100 = newRating
        }
        guard hasStashServer else { return }
        try? await stashClient.setImageRating(
            baseURL: stashServerURL,
            apiKey: stashAPIKey,
            imageId: photo.id,
            rating100: newRating
        )
    }

    func loadVideos() async {
        guard hasStashServer else { return }
        isLoadingVideos = true
        defer { isLoadingVideos = false }
        do {
            videos = try await stashClient.fetchScenes(baseURL: stashServerURL, apiKey: stashAPIKey)
        } catch {
            statusMessage = String(localized: "Videos: \(error.localizedDescription)", comment: "Prefix an error with the name of the tab.")
        }
    }

    func loadAlbums() async {
        guard hasStashServer else { return }
        isLoadingAlbums = true
        defer { isLoadingAlbums = false }
        do {
            albums = try await stashClient.fetchGalleries(baseURL: stashServerURL, apiKey: stashAPIKey)
        } catch {
            statusMessage = String(localized: "Albums: \(error.localizedDescription)", comment: "Prefix an error with the name of the tab.")
        }
    }

    func loadLibrary() async {
        guard hasJellyfinServer else { return }
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        do {
            async let tracks = jellyfinClient.fetchMusicTracks(
                baseURL: jellyfinServerURL,
                accessToken: jellyfinAccessToken,
                userId: jellyfinUserId
            )
            async let vids = jellyfinClient.fetchVideos(
                baseURL: jellyfinServerURL,
                accessToken: jellyfinAccessToken,
                userId: jellyfinUserId
            )
            let loadedTracks = try await tracks
            let loadedVids = try await vids
            musicTracks = loadedTracks
            libraryVideos = loadedVids
            rebuildMusicIndex(for: loadedTracks)
        } catch {
            statusMessage = String(localized: "Library: \(error.localizedDescription)", comment: "Prefix an error with the name of the tab.")
        }
    }

    func rebuildMusicIndex(for tracks: [WatchMusicTrack]) {
        let docs = tracks.map { track in
            RAVEFuzzyDocument(id: track.id, fields: [track.title, track.artist, track.album])
        }
        musicIndex = RAVEFuzzyIndex(weights: [2.0, 1.5, 1.0], documents: docs)
    }

    #if HYPNOS_YOUTUBE
    func resolveYouTube(videoIdOrURL: String) async {
        youtubeError = nil
        let videoId = Self.extractYouTubeVideoId(from: videoIdOrURL)
        guard !videoId.isEmpty else {
            youtubeError = "Enter a YouTube video ID or URL"
            return
        }
        do {
            if let url = try await youtubeClient.resolveStreamURL(videoId: videoId) {
                youtubeResolvedURL = url
            } else {
                youtubeError = "No watchOS-compatible stream found"
            }
        } catch {
            youtubeError = error.localizedDescription
        }
    }

    nonisolated static func extractYouTubeVideoId(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let url = URL(string: trimmed), let host = url.host?.lowercased() {
            if host.contains("youtu.be") {
                return url.pathComponents.dropFirst().first ?? ""
            }
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let v = comps.queryItems?.first(where: { $0.name == "v" })?.value {
                return v
            }
        }
        return trimmed
    }
    #endif

    // MARK: - Launch Arguments (for Simulator & UI Testing)

    private func applyLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        var i = 0
        while i < args.count {
            if args[i] == "-UITestDefault", i + 1 < args.count {
                let pair = args[i + 1].split(separator: "=", maxSplits: 1)
                if pair.count == 2 {
                    let key = String(pair[0])
                    let value = String(pair[1])
                    switch key {
                    case "stashServerURL": stashServerURL = value
                    case "stashAPIKey": stashAPIKey = value
                    case "jellyfinServerURL": jellyfinServerURL = value
                    case "jellyfinAccessToken": jellyfinAccessToken = value
                    case "jellyfinUserId": jellyfinUserId = value
                    default: break
                    }
                }
                i += 2
            } else {
                i += 1
            }
        }
    }
}
