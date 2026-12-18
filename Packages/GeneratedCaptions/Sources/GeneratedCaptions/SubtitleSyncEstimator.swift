import Foundation

/// How far a subtitle file is out of step with the film, from where people
/// speak: no transcription, the ffsubsync / alass idea. The cues and the
/// detected speech become 0/1 signals on a 0.1 s grid, and the shift that
/// overlaps them most (beyond what two unrelated signals of those densities
/// would overlap by chance) is the subtitle's delay.
///
/// Only a constant offset is found. A frame-rate drift (25 vs 23.976 fps
/// timing) or a different cut (ads removed, a director's cut) needs windows
/// across the film and a piecewise fit; see `docs/plans/subtitle-auto-sync.md`.
///
/// Pure Swift, Foundation only: spans in, a delay and its confidence out.
/// `swift test` in Packages/GeneratedCaptions covers it.
public enum SubtitleSyncEstimator {
    /// A stretch of time in seconds.
    public struct Span: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
    }

    public struct Settings: Sendable, Equatable {
        /// Grid resolution, seconds.
        public var step = 0.1
        /// Delays searched, either way, seconds.
        public var maximumShift = 120.0
        /// Pauses in detected speech up to this long are inside one line:
        /// an energy detector breaks a sentence at every short pause, a cue
        /// covers all of it.
        public var speechBridge = 0.4
        /// Speech heard before a result can count as confident. Short windows
        /// find wrong peaks that score as high as right ones (the prototype:
        /// up to 3.5 σ at 20 s); at 90 s and more the two stop overlapping.
        public var minimumSpeechSeconds = 90.0
        /// The best shift, in standard deviations over the mean of all shifts.
        /// Speech that has nothing to do with the cues (another episode's
        /// subtitle) peaked at up to 4.5 σ in 1,890 synthetic trials with 90 s
        /// of speech or more; right answers mostly score 6–10.
        public var minimumPeakScore = 5.5
        /// How far the best shift must stand above the best one outside its
        /// own peak, in standard deviations. A periodic film (or periodic
        /// cues) has several near-equal peaks; then nothing is applied.
        /// Unrelated speech reached 2.3 σ, but never together with a 5 σ peak.
        public var minimumMargin = 2.0
        public init() {}
    }

    public struct Estimate: Sendable, Equatable {
        /// Seconds to add to every cue's time; positive shows the cues later
        /// (`SubtitleController.delay`'s sign).
        public var delay: Double
        /// The best shift's score, in σ over the mean of all shifts.
        public var peakScore: Double
        /// The best shift outside the best one's peak, in σ over the mean.
        public var runnerUpScore: Double
        /// Speech heard inside the analysed audio, seconds.
        public var speechSeconds: Double
        /// Audio analysed, seconds.
        public var coveredSeconds: Double
        /// Enough speech, a high enough peak and a clear margin: safe to apply
        /// without asking.
        public var isConfident: Bool
        public var margin: Double { peakScore - runnerUpScore }
    }

    /// The delay that best lines `cues` (subtitle time) up with `speech`
    /// (film time), searching only where audio was analysed (`covered`, film
    /// time; speech outside it is ignored). Nil when there is nothing to
    /// compare: no analysed audio, no speech in it, or no cue near it.
    public static func estimate(cues: [Span], speech: [Span], covered: [Span],
                                settings: Settings = Settings()) -> Estimate? {
        let step = settings.step
        let shift = max(1, Int((settings.maximumShift / step).rounded()))
        let coveredRanges = ranges(covered, step: step)
        guard let first = coveredRanges.first?.lowerBound, let last = coveredRanges.last?.upperBound else { return nil }
        let bridge = Int((settings.speechBridge / step).rounded())
        let speechRanges = intersect(ranges(speech, step: step, bridging: bridge), coveredRanges)
        let coveredCount = coveredRanges.reduce(0) { $0 + $1.count }
        let speechCount = speechRanges.reduce(0) { $0 + $1.count }
        guard coveredCount > 0, speechCount > 0 else { return nil }

        // Prefix sums of the cue signal, over every index a shifted window
        // can reach: `prefix[j - origin]` is the number of cue cells before j.
        let origin = first - shift - 1
        let length = last + shift + 2 - origin
        var cells = [Int32](repeating: 0, count: length)
        var anyCue = false
        for range in ranges(cues, step: step) {
            let lower = max(range.lowerBound, origin), upper = min(range.upperBound, origin + length)
            guard lower < upper else { continue }
            anyCue = true
            for j in lower..<upper { cells[j - origin] = 1 }
        }
        guard anyCue else { return nil }
        var prefix = [Int32](repeating: 0, count: length + 1)
        for j in 0..<length { prefix[j + 1] = prefix[j] + cells[j] }
        @inline(__always) func cueCells(_ range: Range<Int>, shiftedBy k: Int) -> Int32 {
            // Cue index j shows at j + k: speech at i meets cue i - k.
            prefix[range.upperBound - k - origin] - prefix[range.lowerBound - k - origin]
        }

        let density = Double(speechCount) / Double(coveredCount)
        var scores = [Double](repeating: 0, count: 2 * shift + 1)
        for k in -shift...shift {
            var overlap: Int32 = 0
            for range in speechRanges { overlap += cueCells(range, shiftedBy: k) }
            var cueTotal: Int32 = 0
            for range in coveredRanges { cueTotal += cueCells(range, shiftedBy: k) }
            scores[k + shift] = Double(overlap) - density * Double(cueTotal)
        }

        let mean = scores.reduce(0, +) / Double(scores.count)
        let sigma = (scores.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(scores.count)).squareRoot()
        guard sigma > 0 else { return nil }
        var best = 0
        for index in scores.indices where scores[index] > scores[best] { best = index }
        // The best shift's own peak: the stretch around it above half its
        // height, and a second either side. A cue's overlap with its speech
        // falls off over about a cue's length, so a fixed exclusion would be
        // too narrow for long cues; real audio's scores ripple, so walking
        // down until they rise again stopped at the first ripple and took the
        // peak's own shoulder for a rival.
        let halfHeight = mean + (scores[best] - mean) / 2
        let shoulder = max(1, Int((1.0 / step).rounded()))
        var low = best, high = best
        while low > 0, scores[low - 1] > halfHeight { low -= 1 }
        while high < scores.count - 1, scores[high + 1] > halfHeight { high += 1 }
        low = max(0, low - shoulder); high = min(scores.count - 1, high + shoulder)
        var runnerUp = -Double.infinity
        for index in scores.indices where index < low || index > high { runnerUp = max(runnerUp, scores[index]) }
        if runnerUp == -.infinity { runnerUp = mean }

        let peakScore = (scores[best] - mean) / sigma
        let runnerUpScore = (runnerUp - mean) / sigma
        let speechSeconds = Double(speechCount) * step
        let confident = speechSeconds >= settings.minimumSpeechSeconds
            && peakScore >= settings.minimumPeakScore
            && peakScore - runnerUpScore >= settings.minimumMargin
        return Estimate(delay: Double(best - shift) * step, peakScore: peakScore, runnerUpScore: runnerUpScore,
                        speechSeconds: speechSeconds, coveredSeconds: Double(coveredCount) * step,
                        isConfident: confident)
    }

    /// Spans as sorted, joined index ranges on the grid; ranges at most
    /// `bridging` cells apart become one.
    static func ranges(_ spans: [Span], step: Double, bridging: Int = 0) -> [Range<Int>] {
        let raw = spans.compactMap { span -> Range<Int>? in
            guard span.start.isFinite, span.end.isFinite else { return nil }
            let lower = Int((span.start / step).rounded()), upper = Int((span.end / step).rounded())
            return upper > lower ? lower..<upper : nil
        }.sorted { $0.lowerBound < $1.lowerBound }
        var joined: [Range<Int>] = []
        for range in raw {
            if let previous = joined.last, range.lowerBound <= previous.upperBound + bridging {
                joined[joined.count - 1] = previous.lowerBound..<max(previous.upperBound, range.upperBound)
            } else {
                joined.append(range)
            }
        }
        return joined
    }

    /// The parts of sorted, disjoint `a` inside sorted, disjoint `b`.
    static func intersect(_ a: [Range<Int>], _ b: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            let lower = max(a[i].lowerBound, b[j].lowerBound), upper = min(a[i].upperBound, b[j].upperBound)
            if lower < upper { result.append(lower..<upper) }
            if a[i].upperBound < b[j].upperBound { i += 1 } else { j += 1 }
        }
        return result
    }
}
