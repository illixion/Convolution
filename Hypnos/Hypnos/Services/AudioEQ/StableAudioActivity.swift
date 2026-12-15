/*
 Hypnos - what Stable Audio is waiting on, for the badge in the picture's corner

 Turning Stable Audio on with the AI speech separation can take a while
 before it is heard: the speech model loads (and compiles for the Neural
 Engine; 28.6 s for the first segment after an install on a Vision Pro,
 2026-12-16), and the remux has to make the "(Stable)" copy's segment at
 the playhead before the player can switch to it. The window shows a badge
 meanwhile (`VideoWindowModel.stableAudioActivity`); this is the app-wide
 half of what it reads: whether a model is loading (RAVEMedia's
 `SpeechSeparatorPool`) and how many Stable segments the remux has made.
 */

import Foundation
import Observation
import RAVEMedia

@MainActor
@Observable
final class StableAudioActivity {
    static let shared = StableAudioActivity()

    /// The speech model is loading for Stable Audio.
    private(set) var modelLoading = SpeechSeparatorPool.shared.isLoading
    /// Stable segments the remux has levelled with the speech model since launch; a window
    /// waiting for its switch compares against the count when it switched.
    private(set) var segmentsReady = 0

    @ObservationIgnored private var loadingToken: UUID?

    private init() {
        loadingToken = SpeechSeparatorPool.shared.observeLoading { loading in
            Task { @MainActor in StableAudioActivity.shared.modelLoading = loading }
        }
    }

    /// From the remux's processor, on its own thread, after each segment.
    nonisolated static func noteSegmentReady() {
        Task { @MainActor in shared.segmentsReady += 1 }
    }
}
