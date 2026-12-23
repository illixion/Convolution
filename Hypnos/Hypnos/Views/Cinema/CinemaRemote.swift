//
//  CinemaRemote.swift
//  Hypnos
//
//  What the forearm remote (`ForearmSleeve`) shows while a picture is in the cinema's space (HUD
//  or Big Screen): RAVE Engine's `RAVESleevePresets.mediaRemote` without its title (the picture
//  names what plays, a seek bar, and back / play-pause / forward / next. Volume, HUD
//  stabilization, Recenter and Window are on the palm side so the seek bar stays easy to reach.
//
//  Big Screen had no controls in the space at all (they stayed in the window, behind the
//  viewer or across the room), and the HUD's strip hides with the chrome. The sleeve is the
//  portfolio's hand-anchored HUD (RAVEEngine's CLAUDE.md, "About `RAVESleeve`").
//

#if os(visionOS)

import DebugTrace
import QuartzCore
import RAVEFilm
import RAVEPanel
import SwiftUI

@MainActor
final class CinemaRemote: SleeveRemote {
    static let shared = CinemaRemote()

    private typealias Tile = RAVESleevePresets.MediaTile

    /// Seconds Back and Forward jump.
    static let skipSeconds = 10

    /// The cinema's own tiles, under the media remote's.
    enum SpaceTile {
        static let recenter = "cinema.recenter"
        static let window = "cinema.window"
        static let stabilization = "cinema.stabilization"
    }

    private enum SpaceAction {
        static let recenter = "cinema.recenter"
        static let window = "cinema.window"
        static let stabilization = "cinema.stabilization"
    }

    let kind = "cinema"
    let layout: RAVESleeveLayout = {
        // Match the hold on the regular visionOS player controls.
        var page = RAVESleevePresets.mediaRemote(skipSeconds: CinemaRemote.skipSeconds, seekHoldSeconds: 0.4)
        page.rows.removeAll { row in row.contains { $0.id == Tile.title } }
        let controls = RAVESleevePage("cinema.controls", title: String(localized: "Cinema", comment: "Page of the forearm remote"), rows: [
            [RAVESleeveTile(Tile.volume, .slider(RAVESleeveAction(RAVESleevePresets.MediaAction.volume)),
                            label: String(localized: "Volume"), span: 4)],
            [RAVESleeveTile(SpaceTile.stabilization, .slider(RAVESleeveAction(SpaceAction.stabilization)),
                            label: String(localized: "Stabilization", comment: "How steady the head-locked picture stays"), span: 4)],
            [
                RAVESleeveTile(SpaceTile.recenter, .button(RAVESleeveAction(SpaceAction.recenter)),
                               label: String(localized: "Recenter", comment: "Button"), icon: "scope", span: 2),
                RAVESleeveTile(SpaceTile.window, .button(RAVESleeveAction(SpaceAction.window)),
                               label: String(localized: "Window", comment: "Forearm remote button: return the video to its window"), icon: "macwindow", span: 2),
            ],
        ])
        return RAVESleeveLayout(outer: [page], inner: [controls])
    }()

    /// The player this frame, read once in `refresh`.
    private var current: Player?
    private var sameItem = false

    private let logger = DebugLogger(subsystem: "com.illixion.hypnos", category: "Sleeve")

    private init() {}

    var isActive: Bool { Cinema.shared.mode.showsPicture && Player.current != nil }

    func refresh(_ wearer: RAVESleeveWearer) {
        let player = Player.current
        sameItem = current?.identity == player?.identity
        if !sameItem {
            for source in [RAVESleeveInputSource.indirect, .touch] {
                wearer.host.sleeve.pressEnded(Tile.progress, now: CACurrentMediaTime(), source: source, cancelled: true)
            }
        }
        current = player
        guard let player else {
            for id in [Tile.progress, Tile.back, Tile.playPause, Tile.forward, Tile.next, Tile.volume,
                       SpaceTile.stabilization] {
                set(wearer, id, RAVESleeveTileState(disabled: true))
            }
            return
        }
        let duration = player.duration
        let seekable = duration > 0
        let fraction = seekable ? Float(min(max(player.time / duration, 0), 1)) : 0
        let shownTime = wearer.sleeve.sliderPreview(Tile.progress).map { Double($0) * duration } ?? player.time
        set(wearer, Tile.progress, RAVESleeveTileState(
            fraction: fraction,
            text: seekable ? "\(Self.clock(shownTime)) / \(Self.clock(duration))" : Self.clock(shownTime),
            disabled: !seekable))
        set(wearer, Tile.back, RAVESleeveTileState(disabled: !seekable))
        set(wearer, Tile.forward, RAVESleeveTileState(disabled: !seekable))
        set(wearer, Tile.playPause, RAVESleeveTileState(isOn: player.isPlaying, text: player.isPlaying ? String(localized: "Pause") : String(localized: "Play", comment: "Button")))
        set(wearer, Tile.next, RAVESleeveTileState(disabled: !player.canPlayNext))
        set(wearer, Tile.volume, RAVESleeveTileState(fraction: Float(player.volume),
                                                     text: player.isMuted ? String(localized: "Muted") : String(localized: "Volume \(Int((player.volume * 100).rounded()))%", comment: "Forearm remote volume tile")))
        set(wearer, SpaceTile.stabilization, RAVESleeveTileState(
            fraction: Cinema.shared.hudStabilization,
            text: String(localized: "Stabilization \(Int((Cinema.shared.hudStabilization * 100).rounded()))%", comment: "Forearm remote stabilization tile"),
            disabled: Cinema.shared.mode != .hud))
    }

    func handle(_ event: RAVESleeveEvent, _ wearer: RAVESleeveWearer) {
        guard let action = event.action else { return }
        let cinema = Cinema.shared
        switch (action.id, event.kind) {
        case (SpaceAction.recenter, .fired):
            logger.info("Sleeve: recenter by \(event.source.rawValue, privacy: .public)")
            cinema.placeInFront()
            return
        case (SpaceAction.window, .fired):
            guard let owner = cinema.owner else { return }
            logger.info("Sleeve: back to the window by \(event.source.rawValue, privacy: .public)")
            Task { await cinema.returnToWindow(owner) }
            return
        case (SpaceAction.stabilization, .value(let fraction)):
            guard cinema.mode == .hud else { return }
            cinema.hudStabilization = fraction
            return
        default:
            break
        }
        guard let player = current else { return }
        typealias Action = RAVESleevePresets.MediaAction
        switch (action.id, event.kind) {
        case (Action.play, .toggled(let play)):
            logger.info("Sleeve: \(play ? "play" : "pause", privacy: .public) by \(event.source.rawValue, privacy: .public)")
            player.setPlaying(play)
        case (Action.skip, .fired):
            guard let seconds = action.argument.flatMap(Double.init) else { return }
            logger.info("Sleeve: skip \(Int(seconds), privacy: .public) s by \(event.source.rawValue, privacy: .public)")
            player.skip(by: seconds)
        case (Action.next, .fired):
            logger.info("Sleeve: next by \(event.source.rawValue, privacy: .public)")
            player.playNext()
        case (Action.seek, .value(let fraction)):
            guard sameItem, wearer.snapshot?.isTracked == true,
                  wearer.snapshot?.tiles.contains(where: { $0.tile.id == Tile.progress && $0.opacity > 0.5 }) == true else { return }
            player.seek(toFraction: Double(fraction))
        case (Action.volume, .value(let fraction)):
            player.setVolume(Double(fraction))
        default:
            break
        }
    }

    func released() {
        current = nil
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0).rounded())
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - The player behind the remote

/// The cinema's owner as a transport: the film player, or the video window whose
/// picture is in the space. The same calls its own controls make.
@MainActor
private struct Player {
    enum Identity: Equatable {
        case film(String)
        case video(ObjectIdentifier, String)
    }

    let identity: Identity
    let isPlaying: Bool
    let time: Double
    let duration: Double
    let volume: Double
    let isMuted: Bool
    let canPlayNext: Bool
    let setPlaying: (Bool) -> Void
    let skip: (Double) -> Void
    let seek: (Double) -> Void
    let setVolume: (Double) -> Void
    let playNext: () -> Void

    func skip(by seconds: Double) { skip(seconds) }
    func seek(toFraction fraction: Double) { if duration > 0 { seek(fraction * duration) } }

    static var current: Player? {
        let cinema = Cinema.shared
        switch cinema.owner {
        case .film:
            let session = FilmSession.shared
            guard let item = session.loadedItem else { return nil }
            let player = session.player
            return Player(
                identity: .film(item.id),
                isPlaying: player.isPlaying,
                time: player.currentTime, duration: player.duration,
                volume: player.isMuted ? 0 : Double(player.volume), isMuted: player.isMuted, canPlayNext: false,
                setPlaying: { $0 ? player.play() : player.pause() },
                skip: { seconds in
                    let target = player.currentTime + seconds
                    player.seek(to: min(max(target, 0), player.duration > 0 ? player.duration : target))
                },
                seek: { player.seek(to: $0) },
                setVolume: { value in
                    player.volume = Float(value)
                    PlayerVolume.saved = value
                    // Turning the volume up is asking to hear it.
                    if value > 0 { player.isMuted = false }
                },
                playNext: {})
        case .video(let id):
            guard let model = cinema.hudVideoModel, ObjectIdentifier(model) == id else { return nil }
            return Player(
                identity: .video(id, model.video.identity),
                isPlaying: !model.isPaused,
                time: model.currentTime, duration: model.duration,
                volume: model.isMuted ? 0 : model.volume, isMuted: model.isMuted,
                canPlayNext: model.hasNextVideo,
                setPlaying: { [weak model] play in
                    guard let model, model.isPaused == play else { return }
                    model.togglePlayPause()
                },
                skip: { [weak model] in model?.seek(by: $0) },
                seek: { [weak model] in model?.endScrub(at: $0) },
                setVolume: { [weak model] value in
                    guard let model else { return }
                    model.setVolume(value)
                    // Turning the volume up is asking to hear it.
                    if model.isMuted, value > 0 { model.toggleMute() }
                },
                playNext: { [weak model] in model?.nextVideo() })
        case nil:
            return nil
        }
    }
}

#endif
