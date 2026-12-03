/*
 Hypnos - Library feature: starting playback

 One controller behind every Play button in the Library (the hero, a detail
 page's Play/Resume/Start Over, an episode row), so routing, resume, and
 what happens when an episode ends are decided in one place:

 - A series plays its Next Up episode (`MediaServerLibrary.nextUp`).
 - The route comes from `playbackRoute(for:)`: the Atmos `FilmPlayer`, or
   the app's generic video player with a direct or transcoded stream.
 - Resume seeks to the saved position on either route; Start Over doesn't.
   The position is read from the server when Play is pressed, never from
   the item the button was built with: that item is whatever the screen
   loaded, possibly before the last watch (see `LibraryWatchState`).
 - When an episode plays to the end in the tvOS player, the next one starts
   (`episode(after:)`), the way the Apple TV app autoplays a series.

 Presentation is per platform, applied by `.libraryPlayback(_:)`: tvOS has
 one scene, so the players are full-screen covers; visionOS, macOS and iOS
 open the existing "Film Player" / "video-detail" windows (iOS through its
 window router).
 */

import RAVEFilm
import SwiftUI

/// A generic-player presentation: the adapter video plus where to start.
struct LibraryVideoPresentation: Identifiable, Equatable {
    let id = UUID()
    let item: LibraryItem
    let video: GalleryVideo
    let startSeconds: Double?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

@MainActor
@Observable
final class LibraryPlayback {
    /// The item whose route is being resolved, for a spinner on its button.
    private(set) var resolvingItemId: String?
    /// The last failure, shown under the buttons that caused it.
    var error: String?

    /// tvOS: the Atmos player cover.
    var showsFilmPlayer = false
    /// tvOS: the generic player cover. Replacing it while presented swaps
    /// to the next episode.
    var videoPresentation: LibraryVideoPresentation?
    /// Other platforms: a window the view modifier should open, consumed
    /// as soon as it has been.
    var pendingWindow: LibraryVideoPresentation?
    var pendingFilmWindow = false

    private(set) var progressReporter: GenericProgressReporter?

    #if os(tvOS)
    /// The generic player's speed, carried to the next episode as a window
    /// carries it to the next video elsewhere; a new Play starts at 1×.
    var speed: Double = 1
    #endif

    var isResolving: Bool { resolvingItemId != nil }

    /// Plays `item`: a movie or episode directly, a series via its Next Up
    /// episode. `fromStart` ignores any saved position.
    func play(_ item: LibraryItem, fromStart: Bool = false) async {
        guard let library = LibraryService.current(), !isResolving else { return }
        resolvingItemId = item.id
        error = nil
        #if os(tvOS)
        speed = 1
        #endif
        defer { resolvingItemId = nil }
        do {
            // A stop report for the last watch may still be on its way.
            await LibraryWatchState.shared.settled(itemId: item.isPlayable ? item.id : nil)
            var target = item
            if item.isPlayable {
                target = (try? await library.item(id: item.id)) ?? item
            } else {
                guard item.kind == .series, let episode = try await library.nextUp(seriesId: item.id) else {
                    error = String(localized: "Nothing to play in \(item.title) yet.", comment: "The argument is a show's title")
                    return
                }
                target = episode
            }
            try await start(target, fromStart: fromStart, library: library)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Autoplay: the episode after the one that just finished, if any;
    /// otherwise the player closes.
    func playNextEpisode() async {
        guard let finished = videoPresentation?.item, let library = LibraryService.current() else { return }
        progressReporter?.finish(playedToEnd: true)
        progressReporter = nil
        guard let next = try? await library.episode(after: finished) else {
            videoPresentation = nil
            return
        }
        do {
            try await start(next, fromStart: true, library: library)
        } catch {
            videoPresentation = nil
            self.error = error.localizedDescription
        }
    }

    /// The generic player was dismissed: send the final progress report.
    func videoDismissed() {
        // Swapping in the next episode can also fire the cover's onDismiss;
        // only a real dismissal (nothing presented any more) ends reporting.
        guard videoPresentation == nil else { return }
        progressReporter?.finish()
        progressReporter = nil
    }

    private func start(_ item: LibraryItem, fromStart: Bool, library: JellyfinLibrary) async throws {
        let resume = fromStart ? nil : item.userData.resumeSeconds
        var route = try await library.playbackRoute(for: item)
        if case .atmosFilmPlayer = route,
           !(await FilmSession.shared.load(itemId: item.id, name: item.title, productionYear: item.year,
                                            picture: await library.decodedPicture(for: item))) {
            // The film player couldn't open it. Opening its window anyway
            // showed the previous film's last frame with the controls
            // disabled (headset, 2026-10-12). A file plays in the video
            // window instead; a disc has nowhere else to go, so its error
            // shows under Play.
            guard !item.isBlurayDisc, LibraryOfflineStore.shared.record(for: item.id) == nil else {
                throw LibraryPlaybackFailure(message: FilmSession.shared.error ?? String(localized: "The film couldn't be opened."))
            }
            route = .genericPlayer(try await library.streamPlan(itemId: item.id, quality: .preferred,
                                                                resumeSeconds: item.userData.resumeSeconds))
        }
        switch route {
        case .atmosFilmPlayer:
            if let resume { FilmSession.shared.player.seek(to: resume) }
            FilmSession.shared.player.play()
            #if os(tvOS)
            showsFilmPlayer = true
            #else
            pendingFilmWindow = true
            #endif
        case .genericPlayer(let plan):
            let video = LibraryPlaybackCoordinator.makeGalleryVideo(item: item, plan: plan, library: library)
            let presentation = LibraryVideoPresentation(item: item, video: video, startSeconds: resume)
            #if os(tvOS)
            progressReporter = GenericProgressReporter(video: video)
            videoPresentation = presentation
            #else
            // VideoWindowView reports progress itself (see its
            // `reportGenericPlaybackProgress` task).
            pendingWindow = presentation
            #endif
        }
    }
}

/// A playback that couldn't start, with what to show under Play.
struct LibraryPlaybackFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

extension View {
    /// Presents whatever `playback` starts. Attach once per screen that has
    /// Play buttons.
    func libraryPlayback(_ playback: LibraryPlayback) -> some View {
        modifier(LibraryPlaybackPresenter(playback: playback))
    }
}

/// The object-audio film player is on screen: advertise its title as playing.
struct FilmHandoff: ViewModifier {
    @Bindable private var session = FilmSession.shared

    func body(content: Content) -> some View {
        if let item = session.loadedItem, !item.id.hasPrefix("local:") {
            content.libraryHandoff(itemId: item.id, title: item.name, playing: true)
        } else {
            content
        }
    }
}

private struct LibraryPlaybackPresenter: ViewModifier {
    @Bindable var playback: LibraryPlayback
    #if !os(tvOS)
    @OpenWindowProxy private var openWindow
    @PushWindowProxy private var pushWindow
    @Environment(AppModel.self) private var appModel
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .fullScreenCover(isPresented: $playback.showsFilmPlayer) {
                FilmPlayerView()
                    .modifier(FilmHandoff())
            }
            .fullScreenCover(item: $playback.videoPresentation, onDismiss: { playback.videoDismissed() }) { presentation in
                TVVideoPlayerView(
                    video: presentation.video,
                    onProgress: { position, duration, isPaused in
                        playback.progressReporter?.report(currentTime: position, duration: duration, isPaused: isPaused)
                    },
                    startSeconds: presentation.startSeconds,
                    onPlayedToEnd: presentation.item.kind == .episode
                        ? { Task { await playback.playNextEpisode() } }
                        : nil,
                    initialSpeed: playback.speed,
                    onSpeedChange: { playback.speed = $0 }
                )
                // A new episode is a new player, not an update of this one.
                .id(presentation.id)
                .libraryHandoff(itemId: presentation.item.id, title: presentation.item.title, playing: true)
            }
        #else
        content
            .onChange(of: playback.pendingFilmWindow) { _, pending in
                guard pending else { return }
                playback.pendingFilmWindow = false
                // Settings → Always Open In New Window, as the galleries do:
                // off, the player takes this window's place and closing it
                // comes back here.
                if appModel.openMediaInNewWindows {
                    openWindow(id: FilmPlayerView.windowID)
                } else {
                    pushWindow(id: FilmPlayerView.windowID)
                }
            }
            .onChange(of: playback.pendingWindow) { _, presentation in
                guard let presentation else { return }
                playback.pendingWindow = nil
                let pushes = !appModel.openMediaInNewWindows
                var value = VideoWindowValue(video: presentation.video, galleryVideos: [presentation.video],
                                             wasPushed: pushes)
                value.startSeconds = presentation.startSeconds
                if pushes {
                    pushWindow(id: HypnosSceneID.videoDetail, value: value)
                } else {
                    openWindow(id: HypnosSceneID.videoDetail, value: value)
                }
            }
        #endif
    }
}
