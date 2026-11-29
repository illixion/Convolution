//
//  PhotoSleeveRemote.swift
//  Hypnos
//
//  What the forearm remote (`ForearmSleeve`) shows while a photo is in the viewer HUD or a
//  dedicated 3D immersive space: picture name, navigation, modes, return-to-window and
//  adjustments. Immersive spaces have no popovers, so the sleeve carries the controls there.
//
//  Every press makes the same model call the window's own controls make (the 3D menu's
//  `toggleRealityKit3D` / `showFlat` / `toggleAIDepth`, the Adjustments popover's slider curve and
//  commit).
//

#if os(visionOS)

import QuartzCore
import RAVEPanel
import RealityKit
import SwiftUI

@MainActor
final class PhotoSleeveRemote: SleeveRemote {
    enum Tile {
        static let title = "photo.title"
        static let previous = "photo.previous"
        static let chrome = "photo.chrome"
        static let window = "photo.window"
        static let next = "photo.next"
        static let flat = "photo.mode.2d"
        static let realityKit = "photo.mode.rk"
        static let immersive = "photo.mode.immersive"
        static let aiDepth = "photo.mode.ai"
        static let adjust = "photo.adjust"
        static let brightness = "photo.brightness"
        static let contrast = "photo.contrast"
        static let saturation = "photo.saturation"
        static let opacity = "photo.opacity"
        static let distance = "photo.distance"
        static let reset = "photo.reset"
        static let back = "photo.back"
        static let recenter = "photo.recenter"
    }

    private enum Action {
        static let previous = "photo.previous"
        static let next = "photo.next"
        static let chrome = "photo.chrome"
        static let window = "photo.window"
        static let flat = "photo.mode.2d"
        static let realityKit = "photo.mode.rk"
        static let immersive = "photo.mode.immersive"
        static let aiDepth = "photo.mode.ai"
        static let adjustment = "photo.adjustment"
        static let reset = "photo.reset"
        static let recenter = "photo.recenter"
    }

    /// An adjustment slider: what it sets, over the popover's range and default.
    private struct Slider {
        let tile: String
        let label: String
        let range: ClosedRange<Double>
        let defaultValue: Double
        /// Linear like the popover's Opacity, else its curve.
        let linear: Bool
        let keyPath: WritableKeyPath<VisualAdjustments, Double>
    }

    private static let sliders = [
        Slider(tile: Tile.brightness, label: String(localized: "Brightness", comment: "A photo adjustment slider on the forearm remote."), range: -0.5...0.5, defaultValue: 0, linear: false, keyPath: \.brightness),
        Slider(tile: Tile.contrast, label: String(localized: "Contrast", comment: "A photo adjustment slider on the forearm remote."), range: 0.2...5.0, defaultValue: 1, linear: false, keyPath: \.contrast),
        Slider(tile: Tile.saturation, label: String(localized: "Saturation", comment: "A photo adjustment slider on the forearm remote."), range: 0.0...5.0, defaultValue: 1, linear: false, keyPath: \.saturation),
        Slider(tile: Tile.opacity, label: String(localized: "Opacity", comment: "A photo adjustment slider on the forearm remote."), range: 0.01...1.0, defaultValue: 1, linear: true, keyPath: \.opacity),
        Slider(tile: Tile.distance, label: String(localized: "Distance", comment: "A photo adjustment slider on the forearm remote."), range: 0.25...4.0, defaultValue: 1, linear: false, keyPath: \.immersiveScale),
    ]

    static let layout = RAVESleeveLayout(outer: [
        RAVESleevePage("photo", title: String(localized: "Photo", comment: "A page title on the forearm remote."), rows: [
            [RAVESleeveTile(Tile.title, .label, span: 4)],
            [
                RAVESleeveTile(Tile.previous, .button(RAVESleeveAction(Action.previous)), label: String(localized: "Previous", comment: "A button on the forearm remote."), icon: "chevron.backward"),
                RAVESleeveTile(Tile.chrome, .toggle(RAVESleeveAction(Action.chrome)), label: String(localized: "Controls", comment: "A button on the forearm remote."), icon: "slider.horizontal.below.rectangle"),
                RAVESleeveTile(Tile.window, .button(RAVESleeveAction(Action.window)), label: String(localized: "Window", comment: "A button on the forearm remote."), icon: "rectangle.on.rectangle"),
                RAVESleeveTile(Tile.next, .button(RAVESleeveAction(Action.next)), label: String(localized: "Next", comment: "A button on the forearm remote."), icon: "chevron.forward", role: .primary),
            ],
            [
                RAVESleeveTile(Tile.flat, .button(RAVESleeveAction(Action.flat)), label: String(localized: "2D", comment: "A button on the forearm remote."), icon: "rectangle"),
                RAVESleeveTile(Tile.realityKit, .button(RAVESleeveAction(Action.realityKit)), label: String(localized: "RK 3D", comment: "A button on the forearm remote."), icon: "spatial.capture.fill"),
                RAVESleeveTile(Tile.immersive, .button(RAVESleeveAction(Action.immersive)), label: String(localized: "Immersive", comment: "A button on the forearm remote."), icon: "inset.filled.pano"),
                RAVESleeveTile(Tile.aiDepth, .button(RAVESleeveAction(Action.aiDepth)), label: String(localized: "AI 3D", comment: "A button on the forearm remote."), icon: "wand.and.sparkles"),
            ],
            [RAVESleeveTile(Tile.recenter, .button(RAVESleeveAction(Action.recenter)), label: String(localized: "Recenter", comment: "A button on the forearm remote."), icon: "scope", span: 4)],
            [RAVESleeveTile(Tile.adjust, .page("photo.adjust"), label: String(localized: "Adjust", comment: "A button on the forearm remote."), icon: "slider.horizontal.3", span: 4)],
        ]),
        RAVESleevePage("photo.adjust", title: String(localized: "Adjust", comment: "A page title on the forearm remote."), rows: sliders.map { slider in
            [RAVESleeveTile(slider.tile, .slider(RAVESleeveAction(Action.adjustment, argument: slider.tile)),
                            label: slider.label, span: 4)]
        } + [[
            RAVESleeveTile(Tile.reset, .button(RAVESleeveAction(Action.reset)), label: String(localized: "Reset", comment: "A button on the forearm remote."), icon: "arrow.counterclockwise", span: 2),
            RAVESleeveTile(Tile.back, .page("photo"), label: String(localized: "Back", comment: "A button on the forearm remote."), icon: "chevron.backward", span: 2),
        ]]),
    ])

    let kind = "photo"
    var layout: RAVESleeveLayout { Self.layout }

    private weak var model: PhotoWindowModel?
    private let returnToWindow: @MainActor () -> Void
    private let immersiveSession: Bool
    private let recenter: @MainActor () -> Void
    /// A slider being dragged: committed (tracked, and the 3D picture re-baked)
    /// once it is let go, as the popover does after its sliders settle.
    private var pendingAdjustment: (tile: String, seen: TimeInterval)?

    init(
        model: PhotoWindowModel,
        immersiveSession: Bool = false,
        recenter: @escaping @MainActor () -> Void = {},
        returnToWindow: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.immersiveSession = immersiveSession
        self.recenter = recenter
        self.returnToWindow = returnToWindow
    }

    var isActive: Bool { model != nil }

    func refresh(_ wearer: RAVESleeveWearer) {
        guard let model else { return }
        let locked = model.controlsLocked
        let count = model.galleryImages.count
        let name = model.image.title ?? model.image.fileName ?? String(localized: "Photo", comment: "Fallback title for a picture with no name.")
        var title = count > 1
            ? String(localized: "\(model.currentGalleryIndex + 1) of \(count) · \(name)", comment: "Forearm remote title: the picture's place in the gallery, then its name.")
            : name
        if immersiveSession {
            title = String(localized: "Immersive Space · \(title)", comment: "Forearm remote title while the picture is shown in an immersive space.")
        }
        set(wearer, Tile.title, RAVESleeveTileState(text: title))
        set(wearer, Tile.previous, RAVESleeveTileState(disabled: locked || !model.hasPreviousGalleryImage))
        set(wearer, Tile.next, RAVESleeveTileState(disabled: locked || !model.hasNextGalleryImage))
        set(wearer, Tile.chrome, RAVESleeveTileState(isOn: !model.isUIHidden))

        let generating = model.spatial3DImageState == .generating
        let realityKit = model.desiredViewingMode == .spatial3D && !model.isRawSplatMode
        let immersive = model.desiredViewingMode == .spatial3DImmersive && !model.isRawSplatMode
        let flat = !model.is3DMode && !model.isAIDepthMode && !model.isDioramaMode
        set(wearer, Tile.flat, RAVESleeveTileState(isOn: flat, disabled: locked))
        set(wearer, Tile.realityKit, RAVESleeveTileState(isOn: realityKit, disabled: locked || (generating && !realityKit)))
        set(wearer, Tile.immersive, RAVESleeveTileState(isOn: immersive, disabled: locked || (generating && !immersive)))
        set(wearer, Tile.aiDepth, RAVESleeveTileState(
            isOn: model.isAIDepthMode,
            disabled: locked || !model.isAIDepthAvailable || model.isAnimatedImage
                || model.isRealityKitDisplay || model.isProcessingAIDepth))

        let adjustments = model.currentAdjustments
        for slider in Self.sliders {
            let value = adjustments[keyPath: slider.keyPath]
            set(wearer, slider.tile, RAVESleeveTileState(
                fraction: Float(Self.position(of: value, slider)),
                text: "\(slider.label) \(Self.format(value, slider))"))
        }
    }

    func handle(_ event: RAVESleeveEvent, _ wearer: RAVESleeveWearer) {
        guard let model, let action = event.action else { return }
        switch (action.id, event.kind) {
        case (Action.previous, .fired):
            Task { await model.previousGalleryImage() }
        case (Action.next, .fired):
            Task { await model.nextGalleryImage() }
        case (Action.chrome, .toggled(let show)):
            if model.isUIHidden == show { model.toggleUIVisibility() }
        case (Action.window, .fired):
            returnToWindow()
        case (Action.recenter, .fired):
            recenter()
        case (Action.flat, .fired):
            Task {
                await model.showFlat()
                if immersiveSession { returnToWindow() }
            }
        case (Action.realityKit, .fired):
            Task {
                await model.toggleRealityKit3D(immersive: false)
                if immersiveSession { returnToWindow() }
            }
        case (Action.immersive, .fired):
            Task {
                await model.toggleRealityKit3D(immersive: true)
                if immersiveSession { returnToWindow() }
            }
        case (Action.aiDepth, .fired):
            Task {
                await model.toggleAIDepth()
                if immersiveSession { returnToWindow() }
            }
        case (Action.adjustment, .value(let fraction)):
            guard let tile = action.argument, let slider = Self.sliders.first(where: { $0.tile == tile }) else { return }
            // Live, as the popover's sliders are: the flat picture follows at once.
            model.currentAdjustments[keyPath: slider.keyPath] = Self.value(at: Double(fraction), slider)
            pendingAdjustment = (tile, CACurrentMediaTime())
            if tile == Tile.distance, let entity = model.appModel.immersiveLoanEntity {
                let scale = Float(model.currentAdjustments.immersiveScale)
                entity.scale = SIMD3<Float>(scale, scale, model.spatial3DDepthScale(userScale: scale))
            }
        case (Action.reset, .fired):
            // The popover's Reset (auto-enhance is its own toggle and stays).
            model.currentAdjustments.brightness = 0
            model.currentAdjustments.contrast = 1
            model.currentAdjustments.saturation = 1
            model.currentAdjustments.sharpen = 0
            model.currentAdjustments.opacity = 1
            model.currentAdjustments.scale = 1
            model.currentAdjustments.immersiveScale = 1
            commitAdjustments(model)
        default:
            break
        }
    }

    func stepped(_ wearer: RAVESleeveWearer) {
        guard let pending = pendingAdjustment, let model else { return }
        let held = wearer.snapshot?.tiles.first { $0.tile.id == pending.tile }?.isPressed ?? false
        guard !held, CACurrentMediaTime() - pending.seen > 0.12 else { return }
        pendingAdjustment = nil
        commitAdjustments(model, reload: pending.tile != Tile.distance)
    }

    func released() {
        if let model, let pendingAdjustment {
            commitAdjustments(model, reload: pendingAdjustment.tile != Tile.distance)
        }
        pendingAdjustment = nil
    }

    /// What the popover does when its values change: remember them for the
    /// picture, and re-bake a 3D picture (which waits for the values to settle).
    private func commitAdjustments(_ model: PhotoWindowModel, reload: Bool = true) {
        Task { await model.trackAdjustments() }
        if reload { model.reloadImagePresentationWithAdjustments() }
    }

    private static func position(of value: Double, _ slider: Slider) -> Double {
        if slider.linear {
            return (value - slider.range.lowerBound) / (slider.range.upperBound - slider.range.lowerBound)
        }
        return VisualAdjustmentsPopover.sliderPosition(of: value, in: slider.range, defaultValue: slider.defaultValue)
    }

    private static func value(at position: Double, _ slider: Slider) -> Double {
        let t = min(max(position, 0), 1)
        if slider.linear {
            return slider.range.lowerBound + t * (slider.range.upperBound - slider.range.lowerBound)
        }
        return VisualAdjustmentsPopover.value(atSliderPosition: t, in: slider.range, defaultValue: slider.defaultValue)
    }

    private static func format(_ value: Double, _ slider: Slider) -> String {
        if slider.tile == Tile.opacity { return "\(Int((value * 100).rounded()))%" }
        let delta = value - slider.defaultValue
        return abs(delta) < 0.005 ? "0" : String(format: "%+.2f", delta)
    }
}

#endif
