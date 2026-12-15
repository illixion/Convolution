/*
 Hypnos - the Apple TV player as the system's Now Playing app

 `AVPlayerViewController` publishes Now Playing for its player by itself, but
 only while that player makes the sound. With the equalizer's stream path
 (`EQStreamPlayback`, on by default) the sound comes from our own renderer and
 the AVPlayer is muted, and MediaRemote then rules the player out
 ("SetCanBeNowPlayingForPlayer ... NO" in the device log, 2026-12-15): no Now
 Playing card in the Apple TV's Control Center or the iPhone's Apple TV
 remote, nothing to control the episode from. So the player publishes it
 itself, always, the way RAVEFilm's `FilmNowPlaying` does for the film player:
 title, series, artwork and timeline, and play, pause, ±10 s and scrubbing
 routed to the AVPlayer. AVKit's own publishing can't be switched off on tvOS
 (`updatesNowPlayingInfoCenter` is unavailable there); it is the player's,
 this is the app's default center, which is what the system falls back to.
 */

#if os(tvOS)

import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class TVPlayerNowPlaying {
    private weak var player: AVPlayer?
    private var registered: [(MPRemoteCommand, Any)] = []
    private var publishTask: Task<Void, Never>?
    var title = ""
    var subtitle: String?
    var artwork: UIImage? {
        didSet {
            guard artwork !== oldValue else { return }
            artworkItem = artwork.map(Self.makeArtwork)
            publish()
        }
    }
    private var artworkItem: MPMediaItemArtwork?

    /// Nonisolated: MediaPlayer asks for the image on its own queue, and a closure made on the
    /// main actor traps there (`dispatch_assert_queue`, caught by the peer harness 2026-12-15).
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        let cgImage = image.cgImage
        let scale = image.scale
        let size = image.size
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in
            cgImage.map { UIImage(cgImage: $0, scale: scale, orientation: .up) } ?? UIImage()
        }
    }
    /// The playhead to show (the coordinator's, which holds a stream swap's position).
    var playhead: () -> Double = { 0 }
    /// Count of publishes, for the harness (`nowPlayingInfo` endpoint).
    private(set) var publishCount = 0

    init(player: AVPlayer) {
        self.player = player
    }

    func activate() {
        guard registered.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        add(center.playCommand) { $0.play() }
        // As in FilmNowPlaying: the system may send pause to a paused player; it resumes then.
        add(center.pauseCommand) { $0.rate == 0 ? $0.play() : $0.pause() }
        add(center.togglePlayPauseCommand) { $0.rate == 0 ? $0.play() : $0.pause() }
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.skipForwardCommand) { [weak self] player in self?.seek(player, by: 10) }
        add(center.skipBackwardCommand) { [weak self] player in self?.seek(player, by: -10) }
        let position = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let player = self.player,
                  let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            player.seek(to: CMTime(seconds: event.positionTime, preferredTimescale: 600))
            self.publish()
            return .success
        }
        registered.append((center.changePlaybackPositionCommand, position))
        for (command, _) in registered { command.isEnabled = true }
        publishTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.publish()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func deactivate() {
        publishTask?.cancel()
        publishTask = nil
        for (command, target) in registered { command.removeTarget(target) }
        registered.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (AVPlayer) -> Void) {
        let target = command.addTarget { [weak self] _ in
            guard let self, let player = self.player else { return .commandFailed }
            action(player)
            self.publish()
            return .success
        }
        registered.append((command, target))
    }

    private func seek(_ player: AVPlayer, by seconds: Double) {
        let duration = player.currentItem?.duration.seconds ?? 0
        var target = max(0, playhead() + seconds)
        if duration.isFinite, duration > 0 { target = min(target, duration - 1) }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    /// Writes the current state. Also called on every play/pause change.
    func publish() {
        guard !registered.isEmpty, let player else { return }
        let duration = player.currentItem?.duration.seconds ?? 0
        let elapsed = playhead()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed.isFinite ? elapsed : 0,
            MPNowPlayingInfoPropertyPlaybackRate: Double(player.rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(player.defaultRate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if duration.isFinite, duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let subtitle, !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        if let artworkItem { info[MPMediaItemPropertyArtwork] = artworkItem }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        publishCount += 1
    }
}

#endif
