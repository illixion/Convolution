/*
 Hypnos - Library feature: Skip Intro / Skip Credits

 One per player. Loads a Library title's media segments
 (`MediaServerLibrary.mediaSegments`) and answers which one the playhead is
 in, so every player (the video window, the object-audio film player, the
 tvOS and Mac system players) offers the same skip button off the same
 rules:

 - The button shows by itself for the first few seconds of a segment, the
   way Infuse and the Apple TV app offer it, then only while the player's
   controls are up, so a viewer who let the intro run isn't stared at by it.
 - A skip lands half a second before the end of the title at the latest:
   skipping end credits lets the title finish on its own, so the next
   episode autoplays exactly as if the credits had run out.
 - Every skip, SponsorBlock's automatic ones included, can be undone for
   `LibrarySegmentSkipPolicy.undoSeconds` (`UndoSkipButton`): back to where
   it left from, and that segment isn't offered again, since the viewer
   chose to watch it (a wrongly marked SponsorBlock segment, say).
 */

import DebugTrace
import Foundation
import Observation
import RAVEUI
import SwiftUI

@MainActor
@Observable
final class MediaSegmentSkipper {
    private(set) var segments: [LibraryMediaSegment] = []
    @ObservationIgnored private var loadedItemId: String?
    /// The frames the scrubber shows while dragged: Jellyfin's trickplay
    /// sheets or a YouTube video's storyboards. Nil when there are none.
    private(set) var scrubPreview: RAVEScrubPreviewLoader?
    @ObservationIgnored private var scrubPreviewKey: String?

    /// The last skip, while it can still be undone.
    struct Undo: Equatable {
        let segment: LibraryMediaSegment
        /// Where the playhead was when it skipped.
        let returnTo: Double
        /// "Skipped Intro", "Skipped Sponsor".
        let title: String
        /// When it can no longer be undone.
        let deadline: Date
        /// The community server's id for the segment, when it can be voted on (SponsorBlock).
        var segmentID: String? = nil
        /// The colour the skip was drawn in (a SponsorBlock category), for the undo.
        var tint: Color? = nil
        let id = UUID()
    }

    /// Asked after an undo, so a segment the viewer went back to watch can still be rated.
    struct Feedback: Equatable {
        let segmentID: String
        let deadline: Date
        let id = UUID()
    }

    private(set) var undo: Undo?
    private(set) var feedback: Feedback?
    /// The viewer's vote on each segment this session: 1 up, 0 down.
    private(set) var votes: [String: Int] = [:]
    /// Which server segment each segment is (SponsorBlock only).
    @ObservationIgnored var segmentIDs: [LibraryMediaSegment: String] = [:]
    @ObservationIgnored private var feedbackExpiry: Task<Void, Never>?
    /// How long the rate-it bar stays after an undo.
    static let feedbackSeconds: Double = 10
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    /// Segments the viewer went back into: not offered again.
    @ObservationIgnored private var declined: Set<LibraryMediaSegment> = []

    /// How long a segment's button shows without the controls.
    static let promptSeconds = LibrarySegmentSkipPolicy.promptSeconds

    /// Loads the segments for whatever a player is showing: a Library
    /// title's intro/credits, or (sideload builds) a YouTube video's
    /// SponsorBlock segments. Anything else has none.
    func load(videoIdentity: String) async {
        #if HYPNOS_YOUTUBE
        if let id = YouTubeVideoID(videoIdentity: videoIdentity) {
            await loadSponsorBlock(id)
            await loadScrubPreview(key: videoIdentity) { await YouTubeStoryboard.sprites(for: id) }
            return
        }
        #endif
        await load(itemId: LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: videoIdentity))
    }

    /// Fetches the scrub-preview description for `key` (once), replacing any
    /// earlier video's. `sprites` returns nil when the source has none.
    private func loadScrubPreview(key: String?, _ sprites: () async -> RAVEScrubSprites?) async {
        guard key != scrubPreviewKey else { return }
        scrubPreviewKey = key
        scrubPreview = nil
        guard key != nil, let found = await sprites(), scrubPreviewKey == key else { return }
        scrubPreview = RAVEScrubPreviewLoader(sprites: found)
    }

    /// Loads `itemId`'s segments, or clears them for nil (not a Library title).
    func load(itemId: String?) async {
        await loadSegments(itemId: itemId)
        await loadScrubPreview(key: itemId) {
            guard let itemId, let library = LibraryService.current() else { return nil }
            return await library.scrubSprites(itemId: itemId)
        }
    }

    private func loadSegments(itemId: String?) async {
        guard itemId != loadedItemId else { return }
        loadedItemId = itemId
        resetSkips()
        segments = []
        guard let itemId, let library = LibraryService.current() else { return }
        let loaded = (try? await library.mediaSegments(itemId: itemId)) ?? []
        guard loadedItemId == itemId else { return }
        segments = loaded.filter(LibrarySegmentSkipPolicy.eligible)
        if !segments.isEmpty {
            AppLogger.library.info("Skippable segments: \(self.segments.map { "\($0.kind.rawValue) \(Int($0.startSeconds))-\(Int($0.endSeconds))" }.joined(separator: ", "), privacy: .public)")
        }
    }

    #if HYPNOS_YOUTUBE
    /// Which SponsorBlock category each segment is, for its name and colour.
    @ObservationIgnored private var sponsorCategories: [LibraryMediaSegment: SponsorBlockCategory] = [:]
    /// Segments that skip by themselves, with what the undo button calls them.
    @ObservationIgnored private var autoSkipLabels: [LibraryMediaSegment: String] = [:]
    /// Each auto-skip fires once: a viewer who scrubs back into one wants
    /// to watch it.
    @ObservationIgnored private var autoSkipped: Set<LibraryMediaSegment> = []

    /// Everything the server returned, before the length check.
    @ObservationIgnored private var sponsorBlockAll: [SponsorBlock.Segment] = []
    /// The length of the video playing, once a player knows it.
    @ObservationIgnored private var videoLength: Double = 0
    /// The server's own tolerance for "the same video" (an edit or re-upload
    /// that differs by more than this has different timings).
    private static let lengthTolerance: Double = 2

    private func loadSponsorBlock(_ id: YouTubeVideoID) async {
        let key = id.videoIdentity
        guard key != loadedItemId else { return }
        loadedItemId = key
        resetSkips()
        segments = []
        segmentIDs = [:]
        sponsorCategories = [:]
        autoSkipLabels = [:]
        autoSkipped = []
        sponsorBlockAll = []
        videoLength = 0
        // A live broadcast has no segments to mark (and no length to check them against).
        guard !YouTubeLiveStreams.contains(id) else { return }
        let loaded = await SponsorBlock.segments(for: id)
        guard loadedItemId == key else { return }
        sponsorBlockAll = loaded
        applySponsorBlock()
        if !loaded.isEmpty {
            AppLogger.youtube.info("SponsorBlock: \(loaded.map { "\($0.category.rawValue) \(Int($0.start))-\(Int($0.end))" }.joined(separator: ", "), privacy: .public)")
        }
    }

    /// A player reports the video's length: segments cut for a video of a
    /// different length (a re-upload, a trimmed edit) would land in the wrong
    /// place, so they are dropped. Segments with no recorded length stay.
    func noteVideoDuration(_ duration: Double) {
        guard duration.isFinite, duration > 0, abs(duration - videoLength) > 0.5 else { return }
        videoLength = duration
        guard !sponsorBlockAll.isEmpty else { return }
        applySponsorBlock()
    }

    private func applySponsorBlock() {
        let usable = sponsorBlockAll.filter {
            $0.videoDuration <= 0 || videoLength <= 0 || abs($0.videoDuration - videoLength) <= Self.lengthTolerance
        }
        if usable.count != sponsorBlockAll.count {
            AppLogger.youtube.info("SponsorBlock: ignoring \(self.sponsorBlockAll.count - usable.count, privacy: .public) segment(s) cut for a different length")
        }
        segments = usable.map(\.librarySegment).filter(LibrarySegmentSkipPolicy.eligible)
        sponsorCategories = Dictionary(usable.map { ($0.librarySegment, $0.category) },
                                       uniquingKeysWith: { first, _ in first })
        segmentIDs = Dictionary(usable.filter { !$0.uuid.isEmpty }.map { ($0.librarySegment, $0.uuid) },
                                uniquingKeysWith: { first, _ in first })
        autoSkipLabels = [:]
        for segment in usable where segment.category.mode == .auto {
            autoSkipLabels[segment.librarySegment] = segment.category.shortName
        }
    }

    /// The colour and name a SponsorBlock category gets.
    private func sponsorPresentation(_ category: SponsorBlockCategory) -> SkipPresentation {
        let tint = SponsorBlockColors.color(for: category)
        return SkipPresentation(name: category.shortName, tint: tint, label: SponsorBlockColors.labelColor(on: tint))
    }

    /// The auto-skip segment `time` has just entered, marked as skipped.
    func autoSkip(at time: Double) -> (segment: LibraryMediaSegment, label: String)? {
        guard !autoSkipLabels.isEmpty, time.isFinite else { return nil }
        guard let hit = autoSkipLabels.first(where: { segment, _ in
            !autoSkipped.contains(segment) && time >= segment.startSeconds && time < segment.endSeconds - 0.3
        }) else { return nil }
        autoSkipped.insert(hit.key)
        return (hit.key, hit.value)
    }
    #endif

    /// What a skip of `segment` is called and drawn in. A SponsorBlock
    /// segment says its category ("Sponsor"), in that category's colour.
    func presentation(for segment: LibraryMediaSegment) -> SkipPresentation {
        #if HYPNOS_YOUTUBE
        if let category = sponsorCategories[segment] { return sponsorPresentation(category) }
        #endif
        return SkipPresentation(name: segment.name, tint: nil, label: nil)
    }

    /// The segments still offered: all but the ones the viewer went back into.
    private var offerable: [LibraryMediaSegment] {
        declined.isEmpty ? segments : segments.filter { !declined.contains($0) }
    }

    /// The segment `time` is in, if a skip would still save something.
    func segment(at time: Double) -> LibraryMediaSegment? {
        LibrarySegmentSkipPolicy.segment(at: time, in: offerable)
    }

    /// The segment to offer a skip for: within its first seconds always,
    /// later only with the controls up.
    func offered(at time: Double, controlsVisible: Bool) -> LibraryMediaSegment? {
        LibrarySegmentSkipPolicy.offered(at: time, controlsVisible: controlsVisible, in: offerable)
    }

    /// The stretches to mark on the timeline.
    var markedRanges: [ClosedRange<Double>] {
        segments.map { $0.startSeconds ... max($0.startSeconds, $0.endSeconds) }
    }

    /// The colour of each marked stretch, in the same order: a SponsorBlock
    /// category's own, else yellow (the player's default).
    var markedRangeColors: [Color] {
        segments.map { presentation(for: $0).tint ?? .yellow }
    }

    // MARK: Undo

    /// A skip from `time` past `segment` happened: it can be undone for a
    /// few seconds. `name` overrides the segment's own ("Sponsor").
    func noteSkipped(_ segment: LibraryMediaSegment, from time: Double, name: String? = nil) {
        let presented = presentation(for: segment)
        let undo = Undo(segment: segment, returnTo: max(0, min(time, segment.endSeconds)),
                        title: String(localized: "Skipped \(name ?? presented.name)", comment: "Player: a skip that can be undone; the argument is the skipped part, such as Intro or Credits"),
                        deadline: .now.addingTimeInterval(LibrarySegmentSkipPolicy.undoSeconds),
                        segmentID: segmentIDs[segment],
                        tint: presented.tint)
        self.undo = undo
        feedback = nil
        undoExpiry?.cancel()
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LibrarySegmentSkipPolicy.undoSeconds))
            guard !Task.isCancelled, let self, self.undo?.id == undo.id else { return }
            self.undo = nil
        }
    }

    /// Where to go back to, and the segment is no longer offered; nil when
    /// there is nothing to undo.
    func takeUndo() -> Double? {
        guard let undo else { return nil }
        undoExpiry?.cancel()
        self.undo = nil
        declined.insert(undo.segment)
        if let segmentID = undo.segmentID { askForFeedback(on: segmentID) }
        return undo.returnTo
    }

    private func askForFeedback(on segmentID: String) {
        let ask = Feedback(segmentID: segmentID, deadline: .now.addingTimeInterval(Self.feedbackSeconds))
        feedback = ask
        feedbackExpiry?.cancel()
        feedbackExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.feedbackSeconds))
            guard !Task.isCancelled, let self, self.feedback?.id == ask.id else { return }
            self.feedback = nil
        }
    }

    func dismissFeedback() {
        feedbackExpiry?.cancel()
        feedback = nil
    }

    /// Records a vote for `segmentID` and returns what to send the server:
    /// 1 up, 0 down, or 20 to take the same vote back.
    func castVote(up: Bool, for segmentID: String) -> Int {
        let value = up ? 1 : 0
        if votes[segmentID] == value {
            votes[segmentID] = nil
            return 20
        }
        votes[segmentID] = value
        return value
    }

    /// Puts a vote back as it was, when the server refused the change.
    func restoreVote(_ previous: Int?, for segmentID: String) { votes[segmentID] = previous }

    private func resetSkips() {
        undoExpiry?.cancel()
        feedbackExpiry?.cancel()
        undo = nil
        feedback = nil
        declined = []
    }

    /// Where skipping `segment` lands.
    nonisolated static func target(for segment: LibraryMediaSegment, duration: Double) -> Double {
        LibrarySegmentSkipPolicy.target(for: segment, duration: duration)
    }
}

/// Undo for the last skip: "Skipped Sponsor · Undo", a lighter capsule than
/// the skip button's, with a ring running down the seconds left to undo it.
struct UndoSkipButton: View {
    let undo: MediaSegmentSkipper.Undo
    /// The viewer's vote on this segment, and the handler, for skips that can be rated.
    var vote: Int? = nil
    var onVote: ((Bool) -> Void)? = nil
    let action: () -> Void
    @State private var remaining: CGFloat = 1

    var body: some View {
        HStack(spacing: 10) {
            undoButton
            if let onVote { SkipVoteButtons(vote: vote, onVote: onVote) }
        }
    }

    private var undoButton: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().stroke(.secondary.opacity(0.3), lineWidth: 2.5)
                    Circle().trim(from: 0, to: remaining)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.bold))
                }
                .frame(width: 26, height: 26)
                Text(undo.title).foregroundStyle(.secondary)
                Text("Undo").fontWeight(.semibold)
            }
            .font(.headline)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        #if os(iOS) || os(macOS)
        .tint(undo.tint ?? .white)
        #else
        .tint(undo.tint)
        #endif
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // From the time left, so a button made again mid-countdown (the
        // controls showing or hiding) carries on where it was.
        .onAppear {
            let left = max(0, undo.deadline.timeIntervalSinceNow)
            remaining = left / LibrarySegmentSkipPolicy.undoSeconds
            withAnimation(.linear(duration: left)) { remaining = 0 }
        }
        .id(undo.id)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .accessibilityLabel("\(undo.title). Undo")
        .accessibilityIdentifier("player.undoSkip")
    }
}

/// Thumbs up and down for a skipped segment. A vote shows as the filled
/// glyph; pressing it again takes the vote back, which the slashed glyph
/// shows while the pointer is over it.
struct SkipVoteButtons: View {
    let vote: Int?
    let onVote: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VoteGlyphButton(up: true, isSelected: vote == 1, onVote: onVote)
            VoteGlyphButton(up: false, isSelected: vote == 0, onVote: onVote)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }
}

private struct VoteGlyphButton: View {
    let up: Bool
    let isSelected: Bool
    let onVote: (Bool) -> Void
    @State private var hovering = false

    private var symbol: String {
        let base = up ? "hand.thumbsup" : "hand.thumbsdown"
        if isSelected { return hovering ? base + ".slash.fill" : base + ".fill" }
        return base
    }

    var body: some View {
        Button { onVote(up) } label: {
            Image(systemName: symbol)
                .font(.title2)
                .frame(width: 60, height: 56)
                .contentShape(Rectangle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        #if !os(tvOS)
        .onHover { hovering = $0 }
        #endif
        .accessibilityLabel(isSelected ? (up ? "Remove upvote" : "Remove downvote") : (up ? "Upvote segment" : "Downvote segment"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(up ? "player.skipVoteUp" : "player.skipVoteDown")
    }
}

/// After an undo: "Was that skip right?" with the same thumbs, for a segment
/// the viewer went back to watch.
struct SkipFeedbackBar: View {
    let feedback: MediaSegmentSkipper.Feedback
    let vote: Int?
    let onVote: (Bool) -> Void

    var body: some View {
        HStack(spacing: 18) {
            Text("Was that skip right?").font(.headline).foregroundStyle(.secondary)
            SkipVoteButtons(vote: vote, onVote: onVote)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .id(feedback.id)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.skipFeedback")
    }
}

/// How a skip is shown: its name, and for a SponsorBlock category its colour
/// and the text colour that reads on it. nil colours keep the platform's own.
struct SkipPresentation: Equatable {
    var name: String
    var tint: Color?
    var label: Color?
}

/// The skip button: a solid capsule that reads over any picture.
struct SkipSegmentButton: View {
    let segment: LibraryMediaSegment
    var presentation: SkipPresentation? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(presentation.map { "Skip \($0.name)" } ?? segment.skipTitle, systemImage: "forward.end.fill")
                .font(.headline)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
        }
        #if os(visionOS)
        .buttonStyle(.borderedProminent)
        .tint(presentation?.tint)
        .foregroundStyle(presentation?.label ?? .white)
        #elseif os(tvOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.borderedProminent)
        .tint(presentation?.tint ?? .white)
        .foregroundStyle(presentation?.label ?? .black)
        #endif
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .accessibilityIdentifier("player.skipSegment")
    }
}
