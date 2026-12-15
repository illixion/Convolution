/*
 Hypnos - Stable Audio: the switch in the volume popover

 A film's sound, levelled around its dialogue (`StableAudio.swift` in
 MatroskaRemux): quiet speech brought up, effects and music ducked under it
 while someone talks, loud passages brought down. The on-device remux makes
 it as a second copy of each audio track ("English (Stable)"), decoded on
 the device: AAC, AC-3 and E-AC-3 with the system's decoders in every build
 (`SystemAudioDecoding`), DTS and TrueHD with FFmpeg in the sideload edition
 (`FFmpegRemuxDecoding.swift`).

 The copies never appear in the Audio menu. The switch beside the volume
 slider picks between each track and its copy in whichever player plays
 (`VideoWindowModel.setStableAudio`), in 2D and 3D alike, and is remembered
 for every video; while it is on, a remux lists the copies first, so a
 player starts on them.
 */

import Foundation
import MatroskaRemux
import os
import RAVEMedia

enum StableAudioSetting {
    static let key = "video.stableAudioOn"
    static let useMLKey = "video.stableAudioUseML"
    static let duckingDBKey = "video.stableAudioDuckingDB"

    static var isOn: Bool {
        get { HypnosDefaults.store.bool(forKey: key) }
        set { HypnosDefaults.store.set(newValue, forKey: key) }
    }

    static var useML: Bool {
        get {
            HypnosDefaults.store.object(forKey: useMLKey) as? Bool ?? true
        }
        set {
            HypnosDefaults.store.set(newValue, forKey: useMLKey)
        }
    }

    static var duckingDB: Float {
        get {
            let v = HypnosDefaults.store.object(forKey: duckingDBKey) as? Float
            return v ?? 10.0
        }
        set {
            HypnosDefaults.store.set(newValue, forKey: duckingDBKey)
        }
    }
}

extension MatroskaRemuxService {
    /// The decoders the remux may use: FFmpeg's for DTS and TrueHD where
    /// this build has them, the system's for the rest.
    static var audioDecoding: RemuxAudioDecoding {
        #if HYPNOS_FFMPEG
        SystemAudioDecoding.combined(with: FFmpegRemuxDecoder.decoding)
        #else
        SystemAudioDecoding.decoding
        #endif
    }

    /// Every remux offers Stable copies; the switch decides which plays
    /// first.
    static var stableAudioMode: StableAudioMode {
        StableAudioSetting.isOn ? .preferred : .offered
    }

    /// Core ML speech-separation processor for MatroskaRemux `(Stable)` segments
    /// when AI Speech Separation is enabled and the model is installed. Called as a
    /// session opens, so the model is loaded then (`prewarm`), not when the switch
    /// is turned on or the first Stable segment is asked for.
    static func mlStableAudioProcessor() -> (@Sendable (_ channels: inout [[Float]], _ sampleRate: Int) -> Bool)? {
        guard StableAudioSetting.useML,
              let modelURL = SpeechEnhancementModelManager.compiledModelURL() else {
            return nil
        }
        let duckingDB = StableAudioSetting.duckingDB
        SpeechSeparatorPool.shared.prewarm(modelURL)
        return { channels, sampleRate in
            guard sampleRate == Int(SpeechSeparator.sampleRate), !channels.isEmpty else {
                return false
            }
            // Segments can be made at the same time (a seek, the player's read-ahead), and a
            // separator holds one stream's state, so each call checks one out of the shared pool.
            guard let separator = try? SpeechSeparatorPool.shared.checkOut(modelURL) else { return false }
            defer { SpeechSeparatorPool.shared.checkIn(separator, modelURL: modelURL) }
            // The remux decodes to ALAC's order: the centre first, the LFE last (6, 7, 8 channels).
            // A whole segment with its priming, from a fresh state.
            do {
                try separator.processPlanar(&channels, roles: .alac(channelCount: channels.count),
                                            bedDuckMaxDB: duckingDB)
                StableAudioActivity.noteSegmentReady()
                return true
            } catch {
                return false
            }
        }
    }
}
