/*
 Hypnos - Audio Session Configuration

 Central audio-session setup. The app uses a mixable playback category so its
 videos never steal audio focus from other apps (music, other players) on
 visionOS — videos start muted, and even when unmuted they mix rather than
 interrupt.

 Without this, AVPlayer-backed players (native Metal, fake-3D) inherit the
 default `.soloAmbient` category, which interrupts other audio the moment a
 clip with an audio track begins — even while muted. WebKit manages its own
 mixable session, which is why only the native path exhibited the interruption.

 The per-player and per-item *spatial-audio* policies that used to live here
 moved to RAVEMedia (`RAVESpatialAudio.swift`) — the stereo engine applies them
 to every player it creates. This session category stayed: it is a whole-app
 decision about audio focus, not a property of one player.
 */

import AVFoundation
import CoreMedia
import DebugTrace
#if NEXUS_MODULE
import RAVEVoiceEngine
#endif

@MainActor
enum AudioSessionConfig {
    #if !os(macOS)
    private enum PlaybackPolicy {
        case mixed, exclusiveMusic, film

        func apply(to session: AVAudioSession) throws {
            switch self {
            case .mixed: try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            case .exclusiveMusic: try session.setCategory(.playback, mode: .default)
            case .film: try session.setCategory(.playback, mode: .moviePlayback)
            }
        }
    }

    private static var playbackPolicy = PlaybackPolicy.mixed

    /// The media server can discard the app's category, mode, and options.
    /// Restore the configuration here. The player waits for a playback action.
    static func restoreAfterMediaServicesReset() {
        guard !preserveVoiceCapture else { return }
        do {
            try playbackPolicy.apply(to: .sharedInstance())
        } catch {
            AppLogger.appModel.error("Failed to restore audio session after media reset: \(error.logCode, privacy: .public)")
        }
    }
    #endif

    #if os(visionOS)
    static var videoPlaybackNeedsActivation = false

    /// A fresh play request after wake must reactivate the shared session
    /// even if the window that was interrupted is still paused.
    static func activateVideoPlaybackAfterInterruption() {
        guard videoPlaybackNeedsActivation, !preserveVoiceCapture else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            videoPlaybackNeedsActivation = false
            AppLogger.videoWindow.info("Audio session reactivated for video playback")
        } catch {
            AppLogger.videoWindow.error("Couldn't reactivate audio for video playback: \(error.logCode, privacy: .public)")
        }
    }
    #endif

    /// Configure a mixable playback session. Idempotent; safe to call repeatedly.
    ///
    /// `AVAudioSession` doesn't exist on macOS — there is no per-app audio
    /// focus/category system there the way there is on iOS/tvOS/visionOS; a
    /// Mac app's audio always mixes with everything else unless it explicitly
    /// takes exclusive device access (which this app never does). So this is
    /// a no-op on macOS rather than a port.
    static func configureMixedPlayback() {
        #if os(macOS)
        return
        #else
        playbackPolicy = .mixed
        do {
            let session = AVAudioSession.sharedInstance()
            if !preserveVoiceCapture {
                try playbackPolicy.apply(to: session)
            }
        } catch {
            AppLogger.appModel.error("Failed to set mixable audio session: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
        #endif
    }

    /// Longwave-style Music Mode: take audio focus so system transport controls
    /// belong to this player. Speaker Mode restores the mixable app default.
    static func configureExclusiveMusicPlayback() {
        #if os(macOS)
        // macOS has no per-app AVAudioSession focus category.
        return
        #else
        playbackPolicy = .exclusiveMusic
        do {
            let session = AVAudioSession.sharedInstance()
            if !preserveVoiceCapture {
                try playbackPolicy.apply(to: session)
            }
            try session.setActive(true)
        } catch {
            AppLogger.appModel.error("Failed to set exclusive music audio session: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
        #endif
    }

    /// The Nexus process has one audio session shared by every module. Changing
    /// its category while the voice engine owns capture would tear down the
    /// character's microphone, so keep the voice engine's play-and-record
    /// category until capture ends. Standalone Hypnos keeps its own policy.
    private static var preserveVoiceCapture: Bool {
        #if NEXUS_MODULE
        RAVEVoiceEngine.shared.isCapturing
        #else
        false
        #endif
    }

    #if os(tvOS) || os(iOS)
    /// The film player's session while it is showing: not mixable, because
    /// only a non-mixable session can be the Now Playing app — without that,
    /// AirPods' play/pause went to Music, which then took the session and
    /// cut the film off (tvOS, 2026-09-27). `configureMixedPlayback()`
    /// restores the app-wide policy when the player closes.
    static func configureFilmPlayback() {
        playbackPolicy = .film
        do {
            let session = AVAudioSession.sharedInstance()
            try playbackPolicy.apply(to: session)
            try session.setActive(true)
        } catch {
            AppLogger.filmPlayer.error("Failed to set film audio session: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
        }
    }
    #endif
}
