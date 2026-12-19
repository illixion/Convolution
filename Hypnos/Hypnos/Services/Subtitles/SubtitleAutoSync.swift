/*
 Hypnos - a stored SubDL subtitle put in step with the film by itself

 While a subtitle from the store (`SubtitleStore`) is showing with no timing
 correction yet, the film's audio is read ahead of the playhead the way AI
 Captions read it (the remux's or the stream's own audio segments, a film's
 object-audio scene, or the file through `AVAssetReader`), with no speech model:
 only where someone is speaking (`RAVESpeechActivityReader`). Once there is
 enough speech, `SubtitleSyncEstimator` finds the shift that lines the cues up
 with it. A confident answer becomes the subtitle's delay, the store keeps it
 for every device, and the viewer sees "Synced automatically (−2.4 s)" with an
 Undo. An unsure answer changes nothing; the timing control stays theirs.

 It never touches a delay the viewer set (a stored delay, or one changed while
 it listened), and a subtitle it has synced, found in step, or been undone on
 is not tried again (`SubtitleAutoSyncLedger`, a file, never the defaults:
 nothing here may write `HypnosDefaults.store` while a film plays).

 Only a constant offset is found. Frame-rate drift (25 vs 23.976 fps timing)
 and a different cut need windows across the film and a piecewise fit: a
 follow-up, see `docs/plans/subtitle-auto-sync.md`.
 */

import AVFoundation
import DebugTrace
import Foundation
import GeneratedCaptions
import Observation
import RAVEFilm
import RAVEUI

/// Settings → Subtitles → Sync Downloaded Subtitles Automatically.
enum SubtitleAutoSyncSetting {
    static let key = "subtitles.autoSync"
    static var isOn: Bool { HypnosDefaults.store.object(forKey: key) as? Bool ?? true }
}

/// "Synced automatically (−2.4 s)": what was applied, and what Undo goes back to.
struct SubtitleAutoSyncNotice: Equatable {
    var delay: Double
    var previous: Double
    var subtitleID: String

    var title: String {
        String(localized: "Synced automatically (\(Self.seconds(delay)))",
               comment: "Notice after a downloaded subtitle's timing was corrected from the film's speech; the argument is the shift, e.g. −2.4 s")
    }

    /// "−2.4 s", "+0.8 s", with a real minus sign.
    static func seconds(_ value: Double) -> String {
        String(format: "%+.1f s", value).replacingOccurrences(of: "-", with: "\u{2212}")
    }
}

/// Where the film's audio comes from, from a start time; nil when it can't be read.
typealias SpeechReaderOpener = @MainActor (Double) async throws -> (reader: RAVESpeechActivityReader, lookahead: Double)?

@MainActor
@Observable
final class SubtitleAutoSync {
    /// The last sync applied, while its subtitle is still the one showing.
    private(set) var notice: SubtitleAutoSyncNotice?
    /// The notice is new enough to show over the picture.
    private(set) var showsBadge = false
    /// What a "Sync Subtitles Automatically" request is doing or ended with, for the menu (nil when idle).
    private(set) var status: String?
    static let listeningStatus = String(localized: "Listening to the film…", comment: "Subtitle auto-sync status while it listens for speech")
    /// Whether this player's audio can be read, so there is something to sync against.
    var canListen: Bool { opener != nil }

    @ObservationIgnored private var opener: SpeechReaderOpener?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var badgeTask: Task<Void, Never>?
    @ObservationIgnored private var runningFor: String?
    /// Set while the sync itself changes the delay, so the controller doesn't take it for the viewer's.
    @ObservationIgnored private(set) var isApplying = false
    @ObservationIgnored private weak var controller: SubtitleController?

    /// Speech heard before an answer can be trusted (the estimator's own floor).
    static let minimumSpeech = SubtitleSyncEstimator.Settings().minimumSpeechSeconds
    /// Audio listened to before giving up for this opening.
    static let maximumListen = 15 * 60.0
    /// How far ahead of the playhead a stream is read: about what the player buffers itself.
    static let streamLookahead = 60.0
    /// A file on this device: as far as it takes.
    static let fileLookahead = maximumListen

    init(controller: SubtitleController) { self.controller = controller }

    /// The audio of the player now bound; nil when none is (the next subtitle waits for one).
    func setOpener(_ opener: SpeechReaderOpener?) {
        cancel()
        self.opener = opener
        controller?.considerAutoSync()
    }

    /// Stops listening (another track, the viewer's own timing, a new video). The notice stays with its subtitle.
    func cancel() {
        task?.cancel(); task = nil
        runningFor = nil
        if status == Self.listeningStatus { status = nil }
    }

    /// The viewer asked for it: listen to the film now and match whichever subtitle is showing (a stored
    /// one, a server's external track or a file), whatever was tried before. Needs the same minutes of
    /// speech as the automatic run; the result is the notice, or a line in `status`.
    func syncNow() {
        guard let controller, let id = controller.syncSubtitleID else { return }
        guard let opener else {
            status = String(localized: "This player's audio can't be read.", comment: "Subtitle auto-sync status")
            return
        }
        let spans = Self.spokenSpans(controller.cues?.cues ?? [])
        guard spans.count >= 20 else {
            status = String(localized: "This subtitle has too little dialogue to match.", comment: "Subtitle auto-sync status")
            return
        }
        cancel()
        clearNotice()
        let key = "manual|\(id)"
        runningFor = key
        status = Self.listeningStatus
        task = Task { [weak self] in
            await self?.listen(subtitleID: id, key: key, stillShowing: { [weak controller] in controller?.syncSubtitleID == id },
                               cues: spans, opener: opener, manual: true)
        }
    }

    func clearNotice() {
        notice = nil
        showsBadge = false
        badgeTask?.cancel()
    }

    /// Starts listening for `saved` if it qualifies: the setting is on, nothing set its timing, and it hasn't
    /// been synced, found in step or undone before.
    func consider(_ saved: ActiveSavedSubtitle, cues: [RAVESubtitleCue], delay: Double) {
        let key = SubtitleAutoSyncLedger.key(for: saved)
        guard SubtitleAutoSyncSetting.isOn, runningFor != key, let opener,
              saved.delay == 0, delay == 0 else { return }
        let spans = Self.spokenSpans(cues)
        guard spans.count >= 20 else { return }
        cancel()
        runningFor = key
        let controller = self.controller
        task = Task { [weak self] in
            guard await SubtitleAutoSyncLedger.shared.outcome(for: key) == nil, !Task.isCancelled else { return }
            await self?.listen(subtitleID: saved.id, key: key,
                               stillShowing: { [weak controller] in
                                   controller?.activeSaved?.id == saved.id && controller?.activeSaved?.query == saved.query
                               },
                               cues: spans, opener: opener, manual: false)
        }
    }

    /// Undo: back to the timing before the sync, and never synced automatically again.
    func undo() {
        guard let notice, let controller else { return }
        let key = controller.activeSaved.map(SubtitleAutoSyncLedger.key(for:))
        clearNotice()
        isApplying = true
        controller.delay = notice.previous
        isApplying = false
        if let key { Task { await SubtitleAutoSyncLedger.shared.record(.undone, for: key) } }
        AppLogger.subtitles.info("Subtitle auto-sync undone")
    }

    /// The cues that stand for speech: not a sound description ("[door slams]") or music ("♪ … ♪").
    static func spokenSpans(_ cues: [RAVESubtitleCue]) -> [SubtitleSyncEstimator.Span] {
        cues.compactMap { cue in
            guard cue.image == nil, cue.end > cue.start else { return nil }
            let text = cue.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !isSoundOnly(text) else { return nil }
            return SubtitleSyncEstimator.Span(cue.start, cue.end)
        }
    }

    static func isSoundOnly(_ text: String) -> Bool {
        if text.allSatisfy({ "♪♫♬#*~ \n".contains($0) }) { return true }
        if text.first == "♪" || text.first == "♫" { return true }
        // Every line a bracketed description.
        return text.split(separator: "\n").allSatisfy { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return (line.hasPrefix("[") && line.hasSuffix("]")) || (line.hasPrefix("(") && line.hasSuffix(")"))
        }
    }

    // MARK: Listening

    private func listen(subtitleID: String, key: String, stillShowing: @MainActor () -> Bool,
                        cues: [SubtitleSyncEstimator.Span], opener: SpeechReaderOpener, manual: Bool) async {
        guard let controller else { return }
        let began = ContinuousClock.now
        let baseline = controller.delay
        var reader: RAVESpeechActivityReader?
        var lookahead = Self.streamLookahead
        var earlier: (speech: [SubtitleSyncEstimator.Span], covered: [SubtitleSyncEstimator.Span]) = ([], [])
        var current: RAVESpeechActivityReader.Progress?
        var estimatedAt = 0.0
        var failures = 0
        AppLogger.subtitles.info("Subtitle auto-sync: listening")
        defer { if let reader { Task { await reader.cancel() } } }

        while !Task.isCancelled {
            // Still this subtitle, with the timing nobody has touched.
            guard stillShowing(), controller.delay == baseline, manual || SubtitleAutoSyncSetting.isOn else {
                AppLogger.subtitles.info("Subtitle auto-sync: stopped, the subtitle or its timing changed")
                break
            }
            let playhead = controller.playhead()
            guard playhead.isFinite else { try? await Task.sleep(for: .seconds(1)); continue }
            // A seek outside what this reader covers: keep what it heard, start again at the playhead.
            if let open = reader, let progress = current,
               playhead < progress.covered.start - 1 || playhead > progress.covered.end + 10 {
                earlier.speech += progress.speech
                earlier.covered.append(progress.covered)
                await open.cancel()
                reader = nil; current = nil
            }
            if reader == nil {
                do {
                    guard let opened = try await opener(max(0, playhead)) else {
                        AppLogger.subtitles.info("Subtitle auto-sync: this player's audio can't be read")
                        if manual { status = String(localized: "This player's audio can't be read.", comment: "Subtitle auto-sync status") }
                        break
                    }
                    reader = opened.reader; lookahead = opened.lookahead
                } catch is CancellationError {
                    break
                } catch {
                    failures += 1
                    AppLogger.subtitles.error("Subtitle auto-sync: audio failed to open (\(error.logCode, privacy: .public))")
                    if failures >= 3 { break }
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
            }
            guard let active = reader else { break }
            let heardSoFar = earlier.covered.reduce(0) { $0 + $1.end - $1.start }
            let budget = max(0, Self.maximumListen - heardSoFar)
            let target = min(playhead + lookahead, active.start + budget)
            var moved = false
            if (current?.covered.end ?? active.start) < target, current?.finished != true {
                do {
                    let before = current?.covered.end ?? active.start
                    current = try await active.read(through: target, maximumChunks: 48)
                    moved = (current?.covered.end ?? before) > before + 0.01
                } catch is CancellationError {
                    break
                } catch {
                    AppLogger.subtitles.error("Subtitle auto-sync: audio failed (\(error.logCode, privacy: .public))")
                    await active.cancel()
                    earlier.speech += current?.speech ?? []
                    if let covered = current?.covered { earlier.covered.append(covered) }
                    reader = nil; current = nil
                    failures += 1
                    if failures >= 3 { break }
                    try? await Task.sleep(for: .seconds(5))
                    continue
                }
            }
            let speech = earlier.speech + (current?.speech ?? [])
            let covered = earlier.covered + (current.map { [$0.covered] } ?? [])
            let speechSeconds = Self.total(speech)
            let coveredSeconds = covered.reduce(0) { $0 + max(0, $1.end - $1.start) }
            if speechSeconds >= Self.minimumSpeech, speechSeconds >= estimatedAt + 15 || current?.finished == true {
                estimatedAt = speechSeconds
                let estimate = await Task.detached(priority: .utility) {
                    SubtitleSyncEstimator.estimate(cues: cues, speech: speech, covered: covered)
                }.value
                guard !Task.isCancelled else { break }
                let waited = ContinuousClock.now - began
                if let estimate {
                    AppLogger.subtitles.info("Subtitle auto-sync: \(estimate.delay, format: .fixed(precision: 1), privacy: .public) s, peak \(estimate.peakScore, format: .fixed(precision: 1), privacy: .public) σ, margin \(estimate.margin, format: .fixed(precision: 1), privacy: .public) σ, speech \(estimate.speechSeconds, format: .fixed(precision: 0), privacy: .public) s of \(estimate.coveredSeconds, format: .fixed(precision: 0), privacy: .public) s, after \(waited.components.seconds, privacy: .public) s")
                    DebugTrace.breadcrumbs.mark("subtitles", String(format: "auto-sync estimate %.1f s, peak %.1f, margin %.1f", estimate.delay, estimate.peakScore, estimate.margin))
                }
                if let estimate, estimate.isConfident {
                    guard stillShowing(), controller.delay == baseline else { break }
                    apply(estimate.delay, previous: baseline, subtitleID: subtitleID, key: key)
                    break
                }
            }
            if coveredSeconds >= Self.maximumListen || current?.finished == true {
                AppLogger.subtitles.info("Subtitle auto-sync: no confident match in \(coveredSeconds, format: .fixed(precision: 0), privacy: .public) s of audio; timing left as it is")
                if manual { status = String(localized: "No confident match; the timing is unchanged.", comment: "Subtitle auto-sync status") }
                break
            }
            // Read on at once while the reader is catching up; otherwise wait for the playhead to move.
            try? await Task.sleep(for: moved ? .milliseconds(50) : .seconds(1))
        }
        if status == Self.listeningStatus { status = nil }
        if runningFor == key { runningFor = nil; task = nil }
    }

    private func apply(_ delay: Double, previous: Double, subtitleID: String, key: String) {
        guard let controller else { return }
        let rounded = (delay * 10).rounded() / 10
        // In step already: nothing to apply, nothing to try again.
        guard abs(rounded - previous) >= 0.2 else {
            AppLogger.subtitles.info("Subtitle auto-sync: already in step")
            status = String(localized: "The subtitles are already in step.", comment: "Subtitle auto-sync status")
            Task { await SubtitleAutoSyncLedger.shared.record(.inStep, for: key) }
            return
        }
        isApplying = true
        controller.delay = rounded
        isApplying = false
        Task { await SubtitleAutoSyncLedger.shared.record(.synced, for: key) }
        status = nil
        notice = SubtitleAutoSyncNotice(delay: rounded, previous: previous, subtitleID: subtitleID)
        showsBadge = true
        badgeTask?.cancel()
        badgeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.showsBadge = false
        }
        DebugTrace.breadcrumbs.mark("subtitles", String(format: "auto-sync applied %.1f s", rounded))
    }

    private static func total(_ spans: [SubtitleSyncEstimator.Span]) -> Double {
        // Overlaps (a reader restarted inside what another heard) count once.
        let sorted = spans.sorted { $0.start < $1.start }
        var sum = 0.0, reach = -Double.infinity
        for span in sorted where span.end > reach {
            sum += span.end - max(span.start, reach)
            reach = span.end
        }
        return sum
    }
}

/// Which stored subtitles auto-sync has finished with: synced, found in step, or undone by the viewer.
/// A small JSON file in Application Support, written off the main actor.
actor SubtitleAutoSyncLedger {
    enum Outcome: String, Codable { case synced, inStep, undone }
    static let shared = SubtitleAutoSyncLedger()

    private var entries: [String: Outcome]?

    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SubtitleStore", isDirectory: true)
            .appendingPathComponent("auto-sync.json")
    }

    /// The store, the video and the subtitle: a server-kept subtitle on one item, or one kept on this device.
    nonisolated static func key(for saved: ActiveSavedSubtitle) -> String {
        let video = saved.query.jellyfinItemId.map { "item:\($0)" } ?? "file:\(saved.query.searchFileName.lowercased())"
        let place = saved.store is ServerSubtitleStore ? "server" : "local"
        return "\(place)|\(video)|\(saved.id)"
    }

    func outcome(for key: String) -> Outcome? { load()[key] }

    func record(_ outcome: Outcome, for key: String) {
        var all = load()
        all[key] = outcome
        entries = all
        let url = Self.url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
    }

    private func load() -> [String: Outcome] {
        if let entries { return entries }
        let loaded = (try? Data(contentsOf: Self.url)).flatMap { try? JSONDecoder().decode([String: Outcome].self, from: $0) } ?? [:]
        entries = loaded
        return loaded
    }
}
