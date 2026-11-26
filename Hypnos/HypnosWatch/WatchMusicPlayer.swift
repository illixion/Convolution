import AVFoundation
import Foundation
import MediaPlayer
import Observation
import RAVEWatch

/// Standalone watchOS music player with background audio, Now Playing info,
/// and remote command center support, plus optional iPhone remote control via
/// `RAVEWatchSession`.
@Observable
@MainActor
final class WatchMusicPlayer {
    private(set) var queue: [WatchMusicTrack] = []
    private(set) var currentIndex: Int = 0
    private(set) var isPlaying: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    var playbackSource: RAVEWatchPlaybackSource = .watch
    private(set) var phoneNowPlaying: RAVEWatchNowPlaying?

    private var player: AVPlayer?
    private var timeObserver: Any?

    var currentTrack: WatchMusicTrack? {
        guard queue.indices.contains(currentIndex) else { return nil }
        return queue[currentIndex]
    }

    init() {
        configureRemoteCommands()
    }

    func updatePhoneNowPlaying(_ snapshot: RAVEWatchNowPlaying?) {
        phoneNowPlaying = snapshot
    }

    func play(tracks: [WatchMusicTrack], startingAt index: Int = 0) {
        guard !tracks.isEmpty else { return }
        playbackSource = .watch
        queue = tracks
        currentIndex = max(0, min(index, tracks.count - 1))
        loadCurrentTrack(autoplay: true)
    }

    func togglePlayPause() {
        if playbackSource == .phone {
            RAVEWatchSession.shared.sendCommand("toggle")
            return
        }
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    func nextTrack() {
        if playbackSource == .phone {
            RAVEWatchSession.shared.sendCommand("next")
            return
        }
        guard !queue.isEmpty else { return }
        currentIndex = (currentIndex + 1) % queue.count
        loadCurrentTrack(autoplay: true)
    }

    func previousTrack() {
        if playbackSource == .phone {
            RAVEWatchSession.shared.sendCommand("previous")
            return
        }
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        currentIndex = (currentIndex - 1 + queue.count) % queue.count
        loadCurrentTrack(autoplay: true)
    }

    func seek(to seconds: Double) {
        if playbackSource == .phone {
            RAVEWatchSession.shared.sendCommand("seek", ["to": seconds])
            return
        }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player?.seek(to: target)
        currentTime = max(0, seconds)
        updateNowPlayingInfo()
    }

    private func loadCurrentTrack(autoplay: Bool) {
        guard let track = currentTrack else { return }
        configureAudioSession()

        if let observer = timeObserver, let oldPlayer = player {
            oldPlayer.removeTimeObserver(observer)
            timeObserver = nil
        }

        let item = AVPlayerItem(url: track.streamURL)
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer
        duration = track.duration
        currentTime = 0

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 2),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if time.seconds.isFinite {
                    self.currentTime = time.seconds
                }
            }
        }

        if autoplay {
            newPlayer.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPlaying == false { self?.togglePlayPause() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                if self?.isPlaying == true { self?.togglePlayPause() }
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.nextTrack() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.previousTrack() }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
