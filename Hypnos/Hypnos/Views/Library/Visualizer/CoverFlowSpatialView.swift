/*
 Hypnos - Music visualizer: Cover Flow in real depth, in the window (visionOS).

 The same cards and the same layout maths as the flat view (`CoverFlowLayout`, `CoverCard`), but each card is a
 SwiftUI view attached to a RealityKit entity inside the window's own `RealityView`, so the glass is the system's
 and the cards really turn and recede: the playing song faces you, the others fan out behind it to either side.
 (A SwiftUI card turned with `rotation3DEffect` keeps its glass flat and upright behind the tilted cover, which is
 why the flat view cannot do this.) Drag a card to turn the queue past and the song it lands on plays; tap one to
 play it.

 The scene is moved by one object (`CoverFlowSpatialScene`) that RealityKit's per-frame update drives, so the glide
 between cards is a frame-by-frame approach to a target rather than a SwiftUI animation: a RealityView's
 update closure only runs when SwiftUI state changes, which an animation in flight does not do.
 */

#if os(visionOS)

import RealityKit
import SwiftUI

@MainActor
final class CoverFlowSpatialScene {
    /// The scene on screen, for checking placement in a running app (`inject` with `run`).
    static let live = LiveHandle()
    final class LiveHandle { weak var scene: CoverFlowSpatialScene?; var planeZ: Float = 0; var width: Float = 0 }
    let root = Entity()
    var entries: [MusicCoverFlowEntry] = []
    var music = JellyfinMusicSession.shared
    /// Where the row is, in cards, and where it is heading.
    var position: Double = 0
    var target: Double = 0
    var isDragging = false
    /// Told when a different card comes to the front.
    var onFocus: ((Int) -> Void)?
    var subscription: EventSubscription?

    /// The artwork's width in points. A view attachment draws at about 1360 points to the metre, so the card
    /// (1.12 artwork widths) is a little under a quarter of a metre wide and a good 30 cm tall.
    static let side: CGFloat = 300
    static let pointsPerMetre: Float = 1360
    private static var cardSize: CGSize { CoverCard.size(side: side) }
    private static var cardWidth: Float { Float(cardSize.width) / pointsPerMetre }
    private static var cardHeight: Float { Float(cardSize.height) / pointsPerMetre }

    private let layout = CoverFlowLayout()
    private var cards: [Int: Entity] = [:]
    private var lastFocus = -1

    /// Cards each side of the middle one that are drawn, which with the fan's spacing is what fits a window.
    static let reach = 4
    /// A gap between the farthest card and the window's plane, in metres.
    static let planeMargin: Float = 0.015

    /// Fits the row to the window. Measured on the headset (2026-12-13): a plain window's `RealityView` has its origin
    /// in the middle of a 0.4 m deep slab, the window's flat content is on the slab's back face (scene z = -0.1985
    /// here, the view's local z = 0) and the slab runs toward the viewer. Nothing is drawn behind that face, so the
    /// "negative depth" the cards have is toward it: the row is anchored so the farthest card sits just in front of
    /// the plane and the playing card stands a little forward of the rest. The window's controls stay on the plane, behind
    /// the playing card's forward step, so the cards are what stand out.
    /// The view also cuts content at its edges, so the row is scaled down to leave the outermost card inside them
    /// (a card cut in half was the fifth, with the window at its default size).
    /// `width` and `depth` are the view's, in points. The window's plane is half the slab's depth behind the scene's
    /// origin (measured: the origin is in the middle of the slab, and a conversion of the view's own local origin
    /// gives a different answer in `make` than in `update`, so the slab's size is what is trusted).
    func fit(in content: RealityViewContent, width: CGFloat, depth: CGFloat) {
        let size = content.convert(Size3D(width: width, height: 1, depth: depth), from: .local, to: .scene)
        fit(widthInMetres: Float(size.x), planeZ: -Float(size.z) / 2)
    }

    func fit(widthInMetres width: Float, planeZ: Float) {
        let halfSpan = Float(layout.firstOffset + layout.spacing * Double(Self.reach - 1)) + 0.5 * Float(cos(layout.sideAngle * .pi / 180)) + 0.1
        let scale = min(1, 0.96 * (width / 2) / (halfSpan * Self.cardWidth))
        root.scale = .init(repeating: scale)
        root.position.z = planeZ + Self.planeMargin + Float(CoverFlowLayout.maxDepth) * Self.cardWidth * scale
        Self.live.scene = self
        Self.live.planeZ = planeZ
        Self.live.width = width
    }

    func advance(deltaTime: Double) {
        if !isDragging {
            // Eases towards the target, quickly at first, so a tap or a flick settles instead of snapping.
            position += (target - position) * (1 - exp(-8 * min(deltaTime, 0.1)))
            if abs(target - position) < 0.0004 { position = target }
        }
        place()
    }

    private func place() {
        guard let range = layout.visible(around: position, count: entries.count, reach: Self.reach) else {
            for index in Array(cards.keys) { drop(index) }
            return
        }
        for index in Array(cards.keys) where !range.contains(index) { drop(index) }
        let focus = min(max(0, Int(position.rounded())), max(0, entries.count - 1))
        if focus != lastFocus {
            lastFocus = focus
            onFocus?(focus)
        }
        let width = Self.cardWidth
        for index in range {
            let entity = cards[index] ?? makeCard(index)
            let slot = layout.slot(at: Double(index) - position)
            let rotation = simd_quatf(angle: Float(slot.angle) * .pi / 180, axis: [0, 1, 0])
            entity.transform = Transform(scale: .init(repeating: Float(slot.scale)), rotation: rotation,
                                         translation: [Float(slot.x) * width, 0, -Float(slot.depth) * width])
            entity.components.set(OpacityComponent(opacity: Float(slot.opacity)))
        }
    }

    private func drop(_ index: Int) {
        cards[index]?.removeFromParent()
        cards[index] = nil
    }

    /// A queue that changed under the scene: start the cards afresh against the new entries.
    func reset() {
        for index in Array(cards.keys) { drop(index) }
        lastFocus = -1
    }

    private func makeCard(_ index: Int) -> Entity {
        let entity = Entity()
        entity.name = "cover-\(index)"
        setCard(entity, index: index)
        // The card takes pinches and taps as a block.
        let shape = ShapeResource.generateBox(width: Self.cardWidth, height: Self.cardHeight, depth: 0.02)
        entity.components.set(CollisionComponent(shapes: [shape]))
        entity.components.set(InputTargetComponent())
        root.addChild(entity)
        cards[index] = entity
        return entity
    }

    /// Every card carries its own caption: standing in real depth, a nearer card hides the one behind it, so the labels
    /// need none of the flat view's front-card-only rule.
    private func setCard(_ entity: Entity, index: Int) {
        entity.components.set(ViewAttachmentComponent(rootView: CoverCard(item: entries[index].item, music: music, side: Self.side)))
    }

    /// Which card an entity is.
    static func index(of entity: Entity) -> Int? {
        var node: Entity? = entity
        while let current = node {
            if current.name.hasPrefix("cover-"), let index = Int(current.name.dropFirst("cover-".count)) { return index }
            node = current.parent
        }
        return nil
    }

    /// Metres to cards, for a drag.
    static var metresPerCard: Double { Double(cardWidth) * 0.6 }
}

struct CoverFlowSpatialView: View {
    let music: JellyfinMusicSession
    let entries: [MusicCoverFlowEntry]
    let current: Int?
    @Binding var focus: Int
    /// A tap on the playing cover: show or hide the controls.
    var toggleChrome: () -> Void = {}

    @State private var scene = CoverFlowSpatialScene()
    @State private var dragStart: Double?
    @State private var returnTask: Task<Void, Never>?

    var body: some View {
        GeometryReader3D { geometry in
            realityView(width: geometry.size.width, frame: geometry.frame(in: .local))
        }
    }

    private func realityView(width: CGFloat, frame f: Rect3D) -> some View {
        RealityView { content in
            scene.fit(in: content, width: width, depth: f.size.depth)
            scene.entries = entries
            scene.music = music
            scene.position = Double(current ?? 0)
            scene.target = scene.position
            scene.onFocus = { index in if focus != index { focus = index } }
            content.add(scene.root)
            scene.subscription = content.subscribe(to: SceneEvents.Update.self) { event in
                MainActor.assumeIsolated { scene.advance(deltaTime: event.deltaTime) }
            }
        } update: { content in
            scene.fit(in: content, width: width, depth: f.size.depth)
            // What the playing queue is now: keep the scene's copy.
            if scene.entries != entries { scene.entries = entries; scene.reset() }
            scene.music = music
        }
        .gesture(
            DragGesture()
                .targetedToAnyEntity()
                .onChanged { value in
                    if dragStart == nil { dragStart = scene.position; scene.isDragging = true; returnTask?.cancel() }
                    // Metres of drag in the scene, as cards.
                    let metres = Double(value.convert(value.translation3D, from: .local, to: .scene).x)
                    let travelled = -metres / CoverFlowSpatialScene.metresPerCard
                    scene.position = min(max(0, (dragStart ?? 0) + travelled), Double(max(0, entries.count - 1)))
                    scene.target = scene.position
                }
                .onEnded { value in
                    scene.isDragging = false
                    // Where the hand was heading: a short flick goes one cover, a long sweep carries on.
                    let start = dragStart ?? scene.position
                    let carried = -Double(value.convert(value.predictedEndTranslation3D, from: .local, to: .scene).x) / CoverFlowSpatialScene.metresPerCard
                    let landing = Self.landing(from: start, moved: scene.position - start, carried: carried, count: entries.count)
                    scene.target = Double(landing)
                    dragStart = nil
                    if entries.indices.contains(landing), landing != current {
                        returnTask?.cancel()
                        music.jump(to: entries[landing].range.lowerBound)
                    } else {
                        scheduleReturn()
                    }
                }
        )
        .gesture(
            SpatialTapGesture()
                .targetedToAnyEntity()
                .onEnded { value in
                    guard let index = CoverFlowSpatialScene.index(of: value.entity), entries.indices.contains(index) else { return }
                    returnTask?.cancel()
                    if index == current {
                        // The playing cover brings the controls up or away; the transport has the pause button.
                        toggleChrome()
                    } else {
                        scene.target = Double(index)
                        music.jump(to: entries[index].range.lowerBound)
                    }
                }
        )
        .onChange(of: current) { _, new in
            guard let new, dragStart == nil else { return }
            returnTask?.cancel()
            scene.target = Double(new)
        }
        .onDisappear {
            returnTask?.cancel()
            scene.subscription?.cancel()
            scene.reset()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Album covers")
    }

    /// The cover a drag lands on. Little carry past where the hand let go puts the row down on the nearest cover; a flick
    /// goes one cover in its direction, and each further `coversPerStep` of carried momentum adds another.
    static func landing(from start: Double, moved: Double, carried: Double, count: Int, coversPerStep: Double = 4) -> Int {
        guard count > 0 else { return 0 }
        func clamp(_ value: Double) -> Int { min(max(0, Int(value.rounded())), count - 1) }
        guard abs(carried) > 0.5 else { return clamp(start + moved) }
        let steps = 1 + Int((max(0, abs(carried) - 1) / coversPerStep).rounded(.down))
        return clamp(start.rounded() + (carried > 0 ? 1 : -1) * Double(steps))
    }

    /// Off the playing song for a while, the row glides back to it.
    private func scheduleReturn() {
        returnTask?.cancel()
        guard let current else { return }
        returnTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, dragStart == nil else { return }
            scene.target = Double(current)
        }
    }
}

#endif
