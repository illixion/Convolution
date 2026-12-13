/*
 Hypnos - Music visualizer: Cover Flow.

 The album art of the current queue, one cover per run of songs from the same album, the playing album facing
 you in the middle and the rest turned toward it and tucked behind it, like a fanned deck. Only the cover in front
 is captioned, so the labels never overprint. The row is moved by a real `ScrollView` (the physics, the trackpad,
 rubber-banding and VoiceOver are the system's) whose offset drives the cards; the arrow keys or a tap on a cover also
 move through them. The view follows playback on its own and glides back to the playing album after a while if you
 wander off.

 The maths (`CoverFlowLayout`) knows nothing of SwiftUI or Jellyfin, so the flat view here and the visionOS
 RealityKit one (`CoverFlowSpatialView`) place their covers the same way.
 */

#if !os(tvOS)

import DebugTrace
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Layout

/// Where a cover sits at a distance `d` from the middle, in covers (0 = in the middle, 1 = the next one along).
/// Between 0 and 1 it turns and slides smoothly, so a cover passing the middle never jumps.
struct CoverFlowLayout: Equatable, Sendable {
    /// How far the cards beside the middle one are turned toward it.
    var sideAngle: Double = 55
    /// Where the first card beside the middle one sits, in card widths from the middle: close enough that the
    /// middle card overlaps its edge.
    var firstOffset: Double = 0.72
    /// How far apart the cards beyond that are, in card widths: they overlap, like a fanned deck.
    var spacing: Double = 0.2
    /// How far back, in card widths, the cards beside the middle one are pushed.
    var sideDepth: Double = 0.4

    struct Slot: Equatable, Sendable {
        /// Left of the middle is negative; in card widths.
        var x: Double
        /// Degrees about the vertical axis: positive turns the card's face to the right.
        var angle: Double
        /// Card widths away from the viewer (0 in the middle).
        var depth: Double
        var scale: Double
        var opacity: Double
    }

    static func smoothstep(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }

    func slot(at distance: Double) -> Slot {
        let magnitude = abs(distance)
        let sign: Double = distance < 0 ? -1 : 1
        let turn = Self.smoothstep(min(magnitude, 1))
        // Cards on the left face right (positive), cards on the right face left.
        let angle = -sign * sideAngle * turn
        let x = sign * (firstOffset * turn + spacing * max(0, magnitude - 1))
        let beyond = min(max(magnitude - 1, 0), 3)
        let depth = sideDepth * turn + 0.05 * beyond
        let scale = 1 - 0.08 * turn - 0.03 * beyond
        // Far cards dissolve rather than stop at a hard edge.
        let opacity = 1 - Self.smoothstep((magnitude - 4) / 2.4)
        return Slot(x: x, angle: angle, depth: depth, scale: scale, opacity: opacity)
    }

    /// The cards worth drawing around `position`.
    func visible(around position: Double, count: Int, reach: Int = 6) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let lower = max(0, Int(position.rounded(.down)) - reach)
        let upper = min(count - 1, Int(position.rounded(.up)) + reach)
        return lower <= upper ? lower...upper : nil
    }
}

/// Where a flick or a swipe lands, in covers. Shared by the flat view and the visionOS volume so they feel alike.
enum CoverFlowFlick {
    /// How many covers of carry make one more cover: a flick skips one, a long sweep skips more.
    static var coversPerStep: Double {
        DebugTunables.number("coverFlow.flickCoversPerStep", Double(4), range: 1 ... 12, step: 0.5,
                             label: "Cover Flow: covers of momentum per extra skip")
    }

    /// The cover to land on. A hand that put the row down on a cover without a flick (little carry beyond where it
    /// stopped) lands on the nearest one; a flick skips one cover in its direction, and each `coversPerStep` of momentum
    /// beyond the first adds another.
    static func landing(from start: Double, moved: Double, carried: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let top = count - 1
        func clamp(_ value: Double) -> Int { min(max(0, Int(value.rounded())), top) }
        // `carried` is the momentum's travel in covers past the lift; under half a cover is a drag put down.
        guard abs(carried) > 0.5 else { return clamp(start + moved) }
        let direction: Double = carried > 0 ? 1 : -1
        let extra = max(0, abs(carried) - 1) / coversPerStep
        let steps = 1 + Int(extra.rounded(.down))
        return clamp(start.rounded() + direction * Double(steps))
    }
}

// MARK: - What the queue is, as covers

/// A run of queued songs from one album, which Cover Flow shows as one cover.
struct MusicCoverFlowEntry: Identifiable, Equatable {
    /// The queue position of the first song, so unique within the queue.
    var id: Int { range.lowerBound }
    let range: ClosedRange<Int>
    /// The first song of the run: its album's art, and what the labels say.
    let item: JellyfinMusicItem

    /// Consecutive songs of one album share a cover; an album that comes back later is a cover of its own.
    static func entries(from queue: [JellyfinMusicItem]) -> [MusicCoverFlowEntry] {
        var entries: [MusicCoverFlowEntry] = []
        var start = 0
        // The same album is one cover even where the server holds it as two (a split release, a re-import), so it is
        // told by name and album artist when it has a name; a song with no album is a cover of its own.
        func key(_ item: JellyfinMusicItem) -> String {
            guard let album = item.Album?.trimmingCharacters(in: .whitespaces), !album.isEmpty else { return item.AlbumId ?? item.Id }
            return (album + "\u{1F}" + item.artist).lowercased()
        }
        for index in queue.indices {
            let ends = index + 1 == queue.count || key(queue[index + 1]) != key(queue[index])
            if ends {
                entries.append(MusicCoverFlowEntry(range: start...index, item: queue[start]))
                start = index + 1
            }
        }
        return entries
    }

    /// Which entry holds the queue position, found by bisection (queues can be long).
    static func index(of position: Int?, in entries: [MusicCoverFlowEntry]) -> Int? {
        guard let position else { return nil }
        var low = 0, high = entries.count - 1
        while low <= high {
            let middle = (low + high) / 2
            if entries[middle].range.contains(position) { return middle }
            if position < entries[middle].range.lowerBound { high = middle - 1 } else { low = middle + 1 }
        }
        return nil
    }
}

// MARK: - The view

struct CoverFlowView: View {
    let music: JellyfinMusicSession
    let entries: [MusicCoverFlowEntry]
    /// Which entry is playing; the view follows it.
    let current: Int?
    /// Which cover is in front, for the captions: it is the playing one until the listener browses away.
    @Binding var focus: Int

    /// Where the row is, in covers, read off the scroll view's offset on every frame of a drag or a glide.
    @State private var position: Double
    @State private var scrollPosition = ScrollPosition(idType: Int.self)
    @State private var isBrowsing = false
    /// A finger or trackpad moved the row since it last settled, so where it comes to rest is the listener's choice
    /// and is played; a glide the view made itself (following playback) is not.
    @State private var userMoved = false
    @State private var returnTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let layout = CoverFlowLayout()

    init(music: JellyfinMusicSession, entries: [MusicCoverFlowEntry], current: Int?, focus: Binding<Int>) {
        self.music = music
        self.entries = entries
        self.current = current
        _focus = focus
        _position = State(initialValue: Double(current ?? 0))
    }

    private var focused: Int { min(max(0, Int(position.rounded())), max(0, entries.count - 1)) }
    private var glide: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.6) }

    var body: some View {
        GeometryReader { geometry in
            // The card is 1.12 wide and 1.42 tall, in artwork widths; leave room under it for the transport.
            // On a phone the middle card takes half the width, with its neighbours looking in from the sides.
            let side = max(110, min(geometry.size.width * (geometry.size.width < 600 ? 0.5 : 0.26), geometry.size.height * 0.42, 420))
            let card = CoverCard.size(side: side)
            // One scroll step is the gap between neighbouring covers, so a finger moves the row at about its own pace.
            let pitch = max(24, card.width * 0.42)
            ZStack {
                CoverFlowCovers(position: position, entries: entries, music: music, side: side, layout: layout)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(false)
                // The scroll view carries no pictures: it is the physics and the touch, and its offset moves the covers.
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(entries.indices, id: \.self) { index in
                            Color.clear.frame(width: pitch).frame(maxHeight: .infinity).id(index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(CoverFlowScrollTarget(position: position, pitch: pitch, inset: max(0, (geometry.size.width - pitch) / 2), count: entries.count))
                .scrollPosition($scrollPosition, anchor: .center)
                .contentMargins(.horizontal, max(0, (geometry.size.width - pitch) / 2), for: .scrollContent)
                .onScrollGeometryChange(for: Double.self) { scroll in
                    Double((scroll.contentOffset.x + scroll.contentInsets.leading) / pitch)
                } action: { _, new in
                    position = min(max(new, -0.6), Double(max(0, entries.count - 1)) + 0.6)
                }
                .onScrollPhaseChange { _, phase in
                    isBrowsing = phase == .tracking || phase == .interacting || phase == .decelerating
                    if isBrowsing { returnTask?.cancel(); userMoved = true }
                    else if phase == .idle {
                        // A flick or a swipe that came to rest on another cover plays that one.
                        if userMoved, entries.indices.contains(focused), focused != current {
                            userMoved = false
                            music.jump(to: entries[focused].range.lowerBound)
                        } else {
                            userMoved = false
                            scheduleReturn()
                        }
                    }
                }
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                        if let index = cover(at: value.location, in: geometry.size, card: card) { tap(index) }
                    }
                )
            }
        }
        .focusable()
        // The arrow keys work without macOS drawing its focus ring around the whole window.
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onChange(of: focused, initial: true) { _, new in focus = new }
        .sensoryFeedback(.selection, trigger: focused)
        .onAppear {
            if let current { scrollPosition.scrollTo(id: current, anchor: .center) }
            #if DEBUG
            if let start = MusicDebugLaunch.coverFlowStart {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    go(to: min(max(0, start), max(0, entries.count - 1)))
                }
            }
            #endif
        }
        .onChange(of: current) { _, new in
            guard let new, !isBrowsing else { return }
            returnTask?.cancel()
            go(to: new)
        }
        .onChange(of: entries.count) { _, _ in
            // The queue changed under us (a song added, a refill): keep the playing album in the middle.
            if !isBrowsing, let current { scrollPosition.scrollTo(id: current, anchor: .center) }
        }
        .onDisappear { returnTask?.cancel() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Album covers")
        .accessibilityValue(entries.indices.contains(focused) ? entries[focused].item.Album ?? entries[focused].item.Name : "")
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
    }

    // MARK: Moving

    private func go(to index: Int) {
        withAnimation(glide) { scrollPosition.scrollTo(id: index, anchor: .center) }
    }

    /// A step by the keyboard or an accessibility action.
    private func step(_ delta: Int) {
        guard !entries.isEmpty else { return }
        returnTask?.cancel()
        go(to: min(max(0, focused + delta), entries.count - 1))
        scheduleReturn()
    }

    /// Left alone for a while off the playing album, the view glides back to it.
    private func scheduleReturn() {
        returnTask?.cancel()
        guard let current else { return }
        #if DEBUG
        // A launch that parked the row on a cover to look at it keeps it there.
        guard MusicDebugLaunch.coverFlowStart == nil else { return }
        #endif
        returnTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, !isBrowsing, focused != current else { return }
            go(to: current)
        }
    }

    /// A tap on a cover plays it; a tap on the one that is playing pauses or resumes it.
    private func tap(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        returnTask?.cancel()
        if index == current {
            music.toggle()
        } else {
            go(to: index)
            music.jump(to: entries[index].range.lowerBound)
        }
    }

    /// The cover under a point: the front-most card whose turned face holds it.
    private func cover(at point: CGPoint, in size: CGSize, card: CGSize) -> Int? {
        guard let range = layout.visible(around: position, count: entries.count) else { return nil }
        for index in range.sorted(by: { abs(Double($0) - position) < abs(Double($1) - position) }) {
            let slot = layout.slot(at: Double(index) - position)
            let halfWidth = card.width * slot.scale * max(0.35, cos(slot.angle * .pi / 180)) / 2
            let halfHeight = card.height * slot.scale / 2
            let center = CGPoint(x: size.width / 2 + slot.x * card.width, y: size.height * 0.45)
            if abs(point.x - center.x) <= halfWidth, abs(point.y - center.y) <= halfHeight { return index }
        }
        return nil
    }
}

/// Where a flick or a swipe of the row comes to rest: the nearest cover for a drag put down, one cover for a flick, and
/// further for a long sweep (`CoverFlowFlick`).
struct CoverFlowScrollTarget: ScrollTargetBehavior {
    /// The row's position now, in covers, as the body last saw it.
    let position: Double
    let pitch: CGFloat
    /// The scroll content's leading inset, which offsets the row's own coordinates.
    let inset: CGFloat
    let count: Int

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard pitch > 0, count > 0 else { return }
        // Where the system's own momentum would stop, in covers.
        let proposed = Double((target.rect.minX + inset) / pitch)
        let landing = CoverFlowFlick.landing(from: position, moved: 0, carried: proposed - position, count: count)
        target.rect.origin.x = CGFloat(landing) * pitch - inset
    }
}

// MARK: - The covers

/// The cards at a position. Pure drawing: the scroll view above it moves `position`.
private struct CoverFlowCovers: View {
    let position: Double
    let entries: [MusicCoverFlowEntry]
    let music: JellyfinMusicSession
    let side: CGFloat
    let layout: CoverFlowLayout

    var body: some View {
        GeometryReader { geometry in
            let card = CoverCard.size(side: side)
            let centerY = geometry.size.height * 0.45
            ZStack {
                if let range = layout.visible(around: position, count: entries.count) {
                    ForEach(range, id: \.self) { index in
                        let distance = Double(index) - position
                        let slot = layout.slot(at: distance)
                        CoverCard(item: entries[index].item, music: music, side: side,
                                  captionOpacity: 1 - CoverFlowLayout.smoothstep(abs(distance) / 0.7))
                            .shadow(color: .black.opacity(0.4 * slot.opacity), radius: side * 0.06, x: 0, y: side * 0.04)
                            .scaleEffect(slot.scale)
                            .rotation3DEffect(.degrees(slot.angle), axis: (x: 0, y: 1, z: 0), anchor: .center, anchorZ: 0, perspective: 0.5)
                            // Cards farther from the middle also sit a little darker, as if further from the light.
                            .brightness(-0.14 * CoverFlowLayout.smoothstep(abs(distance) / 2))
                            .opacity(slot.opacity)
                            #if os(visionOS)
                            // The layout's depth, which the volume already uses: the cards beside the middle one stand
                            // back from it in the window, instead of all lying on one plane.
                            .offset(z: -slot.depth * card.width)
                            #endif
                            .position(x: geometry.size.width / 2 + slot.x * card.width, y: centerY)
                            .zIndex(-abs(distance))
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}

#endif
