import AVFoundation
import AVKit
import RAVEWatch
import SwiftUI

// MARK: - Root Navigation

struct WatchRootView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if model.musicPlayer.currentTrack != nil || model.musicPlayer.phoneNowPlaying != nil {
                    NavigationLink {
                        WatchNowPlayingView()
                    } label: {
                        Label("Now Playing", systemImage: "waveform")
                            .foregroundStyle(.tint)
                    }
                    .accessibilityIdentifier("watch.nowPlayingRow")
                }

                ForEach(WatchTab.allCases) { tab in
                    NavigationLink {
                        destinationView(for: tab)
                    } label: {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .accessibilityIdentifier(tab.accessibilityIdentifier)
                }
            }
            .navigationTitle("Convolution")
        }
    }

    @ViewBuilder
    private func destinationView(for tab: WatchTab) -> some View {
        switch tab {
        case .pictures:
            WatchPicturesTabView()
        case .videos:
            WatchVideosTabView()
        case .albums:
            WatchAlbumsTabView()
        case .library:
            WatchLibraryTabView()
        #if HYPNOS_YOUTUBE
        case .youtube:
            WatchYouTubeTabView()
        #endif
        case .filters:
            WatchFiltersTabView()
        case .settings:
            WatchSettingsTabView()
        }
    }
}

// MARK: - Pictures Tab (Favorites & Grid)

struct WatchPicturesTabView: View {
    @Environment(HypnosWatchModel.self) private var model
    private let columns = [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)]

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(spacing: 8) {
                Toggle("Favorites Only", isOn: $model.favoritesOnly)
                    .font(.caption2)
                    .padding(.horizontal, 4)
                    .onChange(of: model.favoritesOnly) { _, _ in
                        Task { await model.loadPhotos() }
                    }

                if !model.hasStashServer {
                    ContentUnavailableView(
                        "No Server",
                        systemImage: "photo.stack",
                        description: Text("Sync from iPhone or set Stash URL in Settings.")
                    )
                } else if model.isLoadingPhotos && model.photos.isEmpty {
                    ProgressView("Loading…")
                        .padding(.top, 20)
                } else if model.photos.isEmpty {
                    ContentUnavailableView(
                        model.favoritesOnly ? "No Favorites" : "No Photos",
                        systemImage: "heart.slash"
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 4) {
                        ForEach(model.photos) { photo in
                            NavigationLink {
                                WatchPhotoDetailView(photo: photo)
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    AsyncImage(url: photo.thumbnailURL) { phase in
                                        switch phase {
                                        case .success(let image):
                                            image
                                                .resizable()
                                                .scaledToFill()
                                        case .failure:
                                            Color.gray.opacity(0.25)
                                                .overlay(Image(systemName: "photo"))
                                        default:
                                            Color.gray.opacity(0.15)
                                                .overlay(ProgressView())
                                        }
                                    }
                                    .frame(height: 74)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))

                                    if photo.isFavorite {
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.pink)
                                            .padding(4)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .navigationTitle("Pictures")
        .task {
            if model.photos.isEmpty && model.hasStashServer {
                await model.loadPhotos()
            }
        }
    }
}

struct WatchPhotoDetailView: View {
    @Environment(HypnosWatchModel.self) private var model
    let photo: WatchPhoto
    @State private var zoomScale: Double = 1.0

    var body: some View {
        let current = model.photos.first(where: { $0.id == photo.id }) ?? photo
        ScrollView([.horizontal, .vertical]) {
            AsyncImage(url: current.fullURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(zoomScale)
                case .failure:
                    Image(systemName: "exclamationmark.triangle")
                        .padding()
                default:
                    ProgressView()
                        .padding()
                }
            }
        }
        .focusable()
        .digitalCrownRotation($zoomScale, from: 1.0, through: 3.0, by: 0.1, sensitivity: .medium)
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button {
                    Task { await model.toggleFavorite(for: current) }
                } label: {
                    Image(systemName: current.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(current.isFavorite ? .pink : .primary)
                }
                .accessibilityIdentifier("watch.photo.favoriteButton")
            }
        }
        .navigationTitle(current.title)
    }
}

// MARK: - Videos Tab

struct WatchVideosTabView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        List {
            if !model.hasStashServer {
                ContentUnavailableView(
                    "No Server",
                    systemImage: "video",
                    description: Text("Configure Stash in Settings or sync from iPhone.")
                )
            } else if model.isLoadingVideos && model.videos.isEmpty {
                ProgressView("Loading…")
            } else if model.videos.isEmpty {
                ContentUnavailableView("No Videos", systemImage: "video.slash")
            } else {
                ForEach(model.videos) { video in
                    NavigationLink {
                        WatchVideoPlayerView(title: video.title, url: video.streamURL)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(video.title)
                                .font(.caption)
                                .lineLimit(2)
                            Text(video.sourceLabel)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Videos")
        .task {
            if model.videos.isEmpty && model.hasStashServer {
                await model.loadVideos()
            }
        }
    }
}

struct WatchVideoPlayerView: View {
    let title: String
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView("Loading video…")
            }
        }
        .navigationTitle(title)
        .onAppear {
            let avPlayer = AVPlayer(url: url)
            player = avPlayer
            avPlayer.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

// MARK: - Albums Tab

struct WatchAlbumsTabView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        List {
            if !model.hasStashServer {
                ContentUnavailableView("No Server", systemImage: "rectangle.stack")
            } else if model.isLoadingAlbums && model.albums.isEmpty {
                ProgressView("Loading…")
            } else if model.albums.isEmpty {
                ContentUnavailableView("No Albums", systemImage: "rectangle.stack")
            } else {
                ForEach(model.albums) { album in
                    NavigationLink {
                        WatchPicturesTabView()
                            .onAppear {
                                model.selectedAlbumId = album.id
                                model.favoritesOnly = false
                                Task { await model.loadPhotos() }
                            }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(album.title)
                                .font(.caption)
                                .lineLimit(2)
                            Text("\(album.imageCount) items")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Albums")
        .task {
            if model.albums.isEmpty && model.hasStashServer {
                await model.loadAlbums()
            }
        }
    }
}

// MARK: - Library Tab (Jellyfin Music & Video)

struct WatchLibraryTabView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        List {
            if !model.hasJellyfinServer {
                ContentUnavailableView(
                    "No Jellyfin",
                    systemImage: "rectangle.stack.badge.play",
                    description: Text("Sync Jellyfin from iPhone or enter credentials in Settings.")
                )
            } else {
                Section("Music") {
                    NavigationLink {
                        WatchMusicListView()
                    } label: {
                        Label("Songs (\(model.musicTracks.count))", systemImage: "music.note")
                    }
                    NavigationLink {
                        WatchNowPlayingView()
                    } label: {
                        Label("Now Playing", systemImage: "play.circle")
                    }
                }

                Section("Movies & Shows") {
                    if model.isLoadingLibrary && model.libraryVideos.isEmpty {
                        ProgressView("Loading…")
                    } else if model.libraryVideos.isEmpty {
                        Text("No videos found")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.libraryVideos) { video in
                            NavigationLink {
                                WatchVideoPlayerView(title: video.title, url: video.streamURL)
                            } label: {
                                Label(video.title, systemImage: "film")
                                    .font(.caption)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .task {
            if model.musicTracks.isEmpty && model.libraryVideos.isEmpty && model.hasJellyfinServer {
                await model.loadLibrary()
            }
        }
    }
}

struct WatchMusicListView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            TextField("Search music…", text: $model.musicSearchQuery)
                .accessibilityIdentifier("watch.music.searchField")

            let tracks = model.filteredMusicTracks
            if tracks.isEmpty {
                Text("No matching tracks")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    NavigationLink {
                        WatchNowPlayingView()
                            .onAppear {
                                model.musicPlayer.play(tracks: tracks, startingAt: index)
                            }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.caption)
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .navigationTitle("Music")
    }
}

struct WatchNowPlayingView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        let player = model.musicPlayer
        ScrollView {
            VStack(spacing: 10) {
                Picker("Source", selection: Binding(
                    get: { player.playbackSource },
                    set: { player.playbackSource = $0 }
                )) {
                    ForEach(RAVEWatchPlaybackSource.allCases) { source in
                        Label(source.title, systemImage: source.symbol).tag(source)
                    }
                }
                .pickerStyle(.navigationLink)
                .font(.caption2)

                if player.playbackSource == .phone, let np = player.phoneNowPlaying {
                    Text(np.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(np.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let track = player.currentTrack {
                    if let artURL = track.artworkURL {
                        AsyncImage(url: artURL) { phase in
                            if case .success(let image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                    Text(track.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(track.artist)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Nothing Playing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 16) {
                    Button {
                        player.previousTrack()
                    } label: {
                        Image(systemName: "backward.fill")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("watch.nowPlaying.playPause")

                    Button {
                        player.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Now Playing")
    }
}

// MARK: - YouTube Tab (Sideload-only)

#if HYPNOS_YOUTUBE
struct WatchYouTubeTabView: View {
    @Environment(HypnosWatchModel.self) private var model
    @State private var isResolving = false

    var body: some View {
        @Bindable var model = model
        List {
            Section("Play Video") {
                TextField("Video ID or URL", text: $model.youtubeDirectVideoId)
                    .accessibilityIdentifier("watch.youtube.videoIdField")
                Button {
                    Task {
                        isResolving = true
                        await model.resolveYouTube(videoIdOrURL: model.youtubeDirectVideoId)
                        isResolving = false
                    }
                } label: {
                    if isResolving {
                        ProgressView()
                    } else {
                        Label("Play on Watch", systemImage: "play.fill")
                    }
                }
                .disabled(model.youtubeDirectVideoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isResolving)
            }

            if let error = model.youtubeError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            if let url = model.youtubeResolvedURL {
                NavigationLink {
                    WatchVideoPlayerView(title: "YouTube", url: url)
                } label: {
                    Label("Open Resolved Stream", systemImage: "play.rectangle.fill")
                }
            }
        }
        .navigationTitle("YouTube")
    }
}
#endif

// MARK: - Filters & On This Device Tab

struct WatchFiltersTabView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            Section("Photo Filter") {
                Toggle("Favorites Only", isOn: $model.favoritesOnly)
                Stepper("Min Rating: \(model.minRating100)", value: $model.minRating100, in: 0...100, step: 20)
                if model.selectedAlbumId != nil {
                    Button("Clear Album Filter") {
                        model.selectedAlbumId = nil
                        Task { await model.loadPhotos() }
                    }
                }
            }

            Section("On This Device") {
                Text("\(model.favoritePhotos.count) favorites loaded")
                    .font(.caption2)
                Text("\(model.musicTracks.count) music tracks indexed")
                    .font(.caption2)
            }
        }
        .navigationTitle("Filters")
    }
}

// MARK: - Settings Tab

struct WatchSettingsTabView: View {
    @Environment(HypnosWatchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            Section("iPhone Sync") {
                HStack {
                    Text("iPhone")
                    Spacer()
                    Text(model.isPhoneReachable ? "Connected" : "Background")
                        .font(.caption2)
                        .foregroundStyle(model.isPhoneReachable ? .green : .secondary)
                }
            }

            Section("Stash") {
                TextField("http://server:9999", text: $model.stashServerURL)
                    .font(.caption2)
                    .accessibilityIdentifier("watch.settings.stashURL")
            }

            Section("Jellyfin") {
                TextField("http://server:8096", text: $model.jellyfinServerURL)
                    .font(.caption2)
                    .accessibilityIdentifier("watch.settings.jellyfinURL")
                TextField("User ID", text: $model.jellyfinUserId)
                    .font(.caption2)
            }

            if let status = model.statusMessage {
                Section("Status") {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Settings")
    }
}
