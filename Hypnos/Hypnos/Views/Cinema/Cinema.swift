/*
 Hypnos - the cinema: one immersive space for every player

 A window can't see the head and is held to the system's placement limits,
 so the players can open a mixed immersive space (`Cinema.spaceID`) that does
 what a window can't. One player owns it at a time (`CinemaOwner`): the film
 player or one video window, whichever chose a Cinema mode last; the one it
 took over from goes back to its window.

 - **Room Sound** (film player only): the object audio's stage moves into the
   space and is centred on the wearer's real head (ARKit's device anchor,
   which only an open immersive space receives), facing the film window. The
   window's pose comes from an entity in it (`FilmWindowMarker`) read with
   `transformMatrix(relativeTo: .immersiveSpace)`. The picture stays in the
   window. A video window's sound is visionOS's own, so it has no Room Sound.
 - **Big Screen**: the picture moves onto a screen in the space,
   `screenDistance` metres ahead and `screenWidthDegrees` wide, further and
   larger than a window may go. The film moves its own `videoEntity` (same
   component and renderer, nothing reloads); a video window lends its
   `AVPlayer` to a `VideoPlayerComponent` here, its own picture hidden but
   still mounted, and a WebKit-decoded source (WebM) first switches to the
   server's transcode as AI 3D does. The surroundings dim as in Apple's
   players, the window shows a card with the way back, and the film's room
   has the screen as its front wall. Live 3D and AI 3D move their stereo
   plane onto the screen the same way (the engine lends it and takes it back).
 - **Head-Locked Sound** (`headLockedMode`, one setting for every player): the
   sound turns with the head instead of staying in the room. `always` makes a
   video window's 5.1/7.1 `.fixed` spatial audio and leaves stereo
   unspatialized (`RAVEMediaPolicy.headLockedSound`, which every playing
   `AVPlayer` follows). `byLayout` (Smart Activation) decides per player from
   its probed audio: mono and stereo play head-locked, which keeps their full
   quality, and 5.1/7.1 stays head-tracked, which keeps its spatial features.
   The film's object room is set to the head's pose every frame, which needs
   the space, so a film with `always` opens it even in Window mode; under
   `byLayout` a film is surround, so its room stays put.

 The space asks to coexist with a system environment
 (`immersiveEnvironmentBehavior(.coexist)`, visionOS 26), so Mount Hood and
 the rest stay up around the screen. Our own windows stay visible in our
 mixed space; other apps' windows hide while it is open. An app has one
 immersive space at a time, so opening the cinema closes Spatial 3D first.

 The room follows the head's position slowly (1.5 s), so leaning gives a
 little parallax and walking re-centres it. Positions are set in scene
 space, which in an immersive space is ARKit's origin.

 Subtitles go on the screen too: the owner's `SubtitleController` drawn by
 the same overlay as in its window, as a view attachment scaled to the
 screen. A video window going to its next episode keeps Big Screen: its
 picture stays hidden behind the card for as long as Big Screen is chosen,
 the screen keeps the last picture until the new player is lent, and while
 it holds the screen the window doesn't start AI 3D or a stereo episode's
 3D on its own (`VideoWindowModel.holdsBigScreen`).
 */

#if os(visionOS)
import ARKit
import AudioToolbox
import AVFoundation
import Combine
import DebugTrace
import QuartzCore
import RAVEFilm
import RAVEMedia
import RAVESharedSpace
import RAVEUI
import RealityKit
import simd
import Spatial
import SwiftUI

enum CinemaMode: String, CaseIterable, Identifiable {
    /// No space: picture and sound in the window.
    case window
    /// The film's object audio around the head; the picture stays in the window.
    case roomSound
    /// The picture on a screen in the space.
    case bigScreen
    case hud
    /// A VR video (180°, 360°, fisheye) around the wearer, on our own
    /// sphere (`RAVEVRSphere`), centred where the head was when it started.
    case vr

    var showsPicture: Bool { self == .bigScreen || self == .hud || self == .vr }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .window: String(localized: "Window", comment: "Cinema mode: the video stays in its window")
        case .roomSound: String(localized: "Room Sound", comment: "Cinema mode: the window's sound placed in the room")
        case .bigScreen: String(localized: "Big Screen", comment: "Cinema mode: a large virtual screen")
        case .hud: String(localized: "HUD", comment: "Cinema mode: a head-locked picture")
        case .vr: "VR"
        }
    }
}

extension RAVEHeadLockedSound {
    var title: String {
        switch self {
        case .off: String(localized: "Off", comment: "Head-locked sound setting")
        case .always: String(localized: "Always", comment: "Head-locked sound setting")
        case .byLayout: String(localized: "By Audio Layout", comment: "Head-locked sound setting: depends on stereo or surround")
        }
    }

    var help: String {
        switch self {
        case .off: String(localized: "The sound stays where the video is")
        case .always: String(localized: "The sound turns with your head instead of staying in the room")
        case .byLayout: String(localized: "Stereo and mono turn with your head and keep full quality; surround stays in the room, with its spatial features")
        }
    }
}

/// What the screen's subtitles come from: the owner's controller and clock.
struct CinemaSubtitles {
    let controller: SubtitleController
    let time: @MainActor () -> Double
}

/// What an owner's prompt (skip button, notices) shows, so it is handed to
/// the HUD again only when that changes.
struct CinemaPromptKey: Equatable {
    var inHUD: Bool
    var notices: [String]
    var segment: LibraryMediaSegment?
    var undo: UUID?
    /// The rate-it bar after an undo, with the vote on it.
    var feedback: String? = nil
    /// A YouTube video's Up Next card and its countdown.
    var upNext: String? = nil
}

/// Which player the space is serving.
enum CinemaOwner: Equatable {
    case film
    case video(ObjectIdentifier)

    var modes: [CinemaMode] {
        switch self {
        case .film: CinemaMode.allCases
        case .video: [.window, .bigScreen, .hud, .vr]
        }
    }
}

/// Whoever owns the immersive space the cinema's content lives in, when it is not this app's own:
/// Nexus's shared space, where joining and leaving go through a broker, and a bare
/// `dismissImmersiveSpace()` would close every module's space.
@MainActor
protocol CinemaSpaceHosting: AnyObject {
    /// Puts the cinema's content in the space; true once it is there.
    func joinCinemaSpace() async -> Bool
    /// Takes it out; the space closes if nobody else is in it.
    func leaveCinemaSpace() async
}

@MainActor
@Observable
final class Cinema {
    static let shared = Cinema()
    static let spaceID = "CinemaSpace"

    /// Set by Nexus's module. Nil in this app's own build, where the cinema opens and closes its
    /// own `ImmersiveSpace` through the SwiftUI actions its callers pass.
    @ObservationIgnored var spaceHost: CinemaSpaceHosting?
    /// The actions of the space's own view while it is up, for the HUD's buttons, which are
    /// entities in the space and have no environment to read them from.
    @ObservationIgnored fileprivate var viewActions: (open: OpenImmersiveSpaceAction, dismiss: DismissImmersiveSpaceAction)?

    private(set) var owner: CinemaOwner?
    /// The owner's mode; every other player is in its window.
    private(set) var mode = CinemaMode.window
    /// The space's view is up.
    private(set) var isOpen = false
    /// The space's screen holds the owner's picture, so its window doesn't.
    private(set) var screenAttached = false
    /// The screen's centre (+z toward the viewer), in the space; nil until
    /// a head pose placed it.
    private(set) var screenPose: simd_float4x4?
    /// A video window's player, shown on the screen through a `VideoPlayerComponent`.
    private(set) var screenPlayer: AVPlayer?
    /// What VR the owner's video is (projection and packing), for VR mode.
    private(set) var screenVRFormat: VRFormat?
    /// Where the VR sphere is centred and which way its middle faces: the
    /// head's position and level heading when VR started or was recentred.
    private(set) var vrPose: simd_float4x4?
    /// Each open video window's VR format, so its Cinema menu offers VR.
    private(set) var vrFormats: [ObjectIdentifier: VRFormat] = [:]
    /// Windows whose VR video is seen in VR (their View Mode is VR): for
    /// them HUD keeps the sphere, turned with the head, and Big Screen shows
    /// a square panel looking into it, panned by dragging.
    private(set) var vrViewers: Set<ObjectIdentifier> = []

    func setViewsVR(_ views: Bool, for window: ObjectIdentifier) {
        if views { vrViewers.insert(window) } else { vrViewers.remove(window) }
        if owner == .video(window) { logVRPresentation() }
    }

    private func logVRPresentation() {
        guard case .video(let window) = owner else { return }
        logger.info("Cinema: VR presentation \(self.presentsVR, privacy: .public) (format \(self.screenVRFormat != nil, privacy: .public), viewer \(self.vrViewers.contains(window), privacy: .public), mode \(self.mode.rawValue, privacy: .public))")
    }

    /// The owner's VR video is shown as VR now: around the viewer, in the
    /// HUD or on the Big Screen's panel.
    var presentsVR: Bool {
        guard case .video(let window) = owner, screenVRFormat != nil else { return false }
        return mode == .vr || (vrViewers.contains(window) && (mode == .hud || mode == .bigScreen))
    }
    /// A video window's stereo picture (live 3D or AI 3D), whose plane the
    /// screen borrows from the engine; preferred over `screenPlayer`.
    private(set) var screenStereo: Pseudo3DStereoEngine?
    /// The owner's subtitles, drawn on the screen.
    private(set) var screenSubtitles: CinemaSubtitles?
    /// Taps on the screen, for the owner's window to toggle its controls.
    private(set) var screenTaps = 0
    private(set) var status = "Closed"
    var hudOffset = Cinema.hudHomeOffset
    var hudWidth: Float = Cinema.hudHomeWidth

    /// Where the HUD opens and Recenter takes it, picture-in-picture style:
    /// a small picture 1 m away, low in the right of the view (18° right,
    /// 12° down, 31° wide). It used to open 2 m ahead and 55° wide, a second
    /// big screen that had to be shrunk and pulled in by hand every time
    /// (user, 2026-11-05). Where the wearer then puts it is kept (`save`).
    static let hudHomeWidth: Float = 0.55
    static let hudHomeOffset: SIMD3<Float> = {
        let azimuth: Float = 18 * .pi / 180, elevation: Float = -12 * .pi / 180
        return SIMD3(sinf(azimuth) * cosf(elevation), sinf(elevation), -cosf(azimuth) * cosf(elevation))
    }()
    /// The picture's aspect, reported by the space each frame so the framing
    /// knows how tall it is.
    @ObservationIgnored var hudAspect: Float = 16 / 9

    /// Moves the HUD to `offset`, held where the whole picture stays in view
    /// (`HUDFraming`).
    func moveHUD(to offset: SIMD3<Float>) {
        guard offset.x.isFinite, offset.y.isFinite, offset.z.isFinite else { return }
        hudOffset = HUDFraming.clamp(offset: offset, requestedWidth: hudWidth, aspect: hudAspect)
    }

    /// Pulls the offset back inside the view after the picture's size or shape
    /// changed (a resize, a new aspect), writing only when it moved.
    func refitHUD() {
        let fitted = HUDFraming.clamp(offset: hudOffset, requestedWidth: hudWidth, aspect: hudAspect)
        if simd_distance(fitted, hudOffset) > 1e-4 { hudOffset = fitted }
    }

    /// Recenter (the HUD's own button, the forearm remote's): the picture
    /// straight ahead, at the distance and width it has, its controls under it
    /// in easy reach. It used to go back to where the HUD opens, low in the
    /// right of the view: a HUD already there didn't move ("does nothing"), and
    /// the controls under a picture that low could sit past reach (user,
    /// 2026-11-14). The HUD still opens where it was left, or at home.
    func recenterHUD() {
        let distance = min(HUDFraming.maxDistance, max(HUDFraming.minDistance, simd_length(hudOffset)))
        hudOffset = SIMD3(0, 0, -distance)
        refitHUD()
        save()
    }

    /// The picture in front of the wearer: the HUD recentred, the Big Screen
    /// placed ahead.
    func placeInFront() {
        switch mode {
        case .hud: recenterHUD()
        case .vr: placeVRInFront()
        default: placeScreenInFront()
        }
    }

    /// The wearer let go of the HUD after moving or resizing it: it opens there next time.
    func hudPlacementSettled() { save() }

    /// The skip button and notices the owner wants shown with the HUD's
    /// picture, which its window then doesn't show.
    private(set) var hudPrompt: AnyView?

    func setHUDPrompt(_ prompt: AnyView?, for owner: CinemaOwner) {
        guard self.owner == owner else { return }
        hudPrompt = prompt
    }

    /// How far the HUD's smoothed head may lag the real one right now.
    var hudLagLimits: (rotation: Float, position: Float) {
        HUDFraming.lagLimits(offset: hudOffset, requestedWidth: hudWidth, aspect: hudAspect,
                             stabilization: hudStabilization)
    }

    /// Motion parallax for a video window's AI 3D on the Big Screen: what is
    /// behind the screen follows the wearer's head, as a scene behind a
    /// window does (`updateParallax`). Off by default until the headset says
    /// it is comfortable; persisted.
    var motionParallax = false {
        didSet { if motionParallax != oldValue { save() } }
    }

    /// How much of the follow's range of motion the HUD keeps, 0 ... 1. Less
    /// holds the picture closer to the head (0 locks it); persisted.
    var hudStabilization: Float = 1 {
        didSet {
            let clamped = hudStabilization.isFinite ? min(1, max(0, hudStabilization)) : 1
            if clamped != hudStabilization { hudStabilization = clamped; return }
            scheduleHUDStabilizationSave()
        }
    }

    @ObservationIgnored private var hudStabilizationSaveTask: Task<Void, Never>?

    /// A sleeve drag emits many values; persist the final choice after it settles instead of
    /// writing UserDefaults on every tracking update.
    private func scheduleHUDStabilizationSave() {
        hudStabilizationSaveTask?.cancel()
        hudStabilizationSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// The width the picture is drawn at. The HUD keeps the width it was given
    /// until it is near enough to fill too much of the view, then keeps its
    /// angular size instead, so a close picture shrinks rather than overflows.
    var pictureWidth: Float {
        mode == .hud
            ? HUDFraming.pictureWidth(requested: hudWidth, aspect: hudAspect, distance: simd_length(hudOffset))
            : screenWidth
    }
    weak var hudVideoModel: VideoWindowModel?
    var hudControlsView: AnyView?
    var hudCloseAction: (@MainActor () -> Void)?
    var hudFilmChromeVisible = true

    /// Where the sound sits (see the header): the one setting for every player.
    private(set) var headLockedMode = RAVEHeadLockedSound.off
    /// Every player's sound turns with the head. `.byLayout` is not this: it
    /// locks stereo and mono players only, never the film (object audio is
    /// surround, which keeps its spatial features), so what the film's room
    /// and the space it needs follow is this alone.
    var headLocked: Bool { headLockedMode == .always }

    /// Whether `player`'s sound turns with the head: `.byLayout` asks what the
    /// spatial-audio policy found in its audio (stereo until it knows).
    func headLocked(for player: AVPlayer) -> Bool {
        headLockedMode.locks(multichannel: player.spatialAudioIsMultichannel)
    }
    /// Metres from the head to the screen.
    var screenDistance: Float = 15 {
        // Not saved per step of a drag (a defaults write mid-playback stalls the main thread):
        // `hudPlacementSettled` saves when the wearer lets go.
        didSet { if !draggingScreen { save(); refitScreen() } }
    }
    /// How far above eye level the screen's centre is placed, in degrees seen from
    /// the head (upright only; lying back, the screen goes where the eyes look). A
    /// real cinema screen is above the audience, so the wearer looks up at it, and the
    /// screen stays upright, turned to face the wearer but not tipped. 0 is a level screen.
    var screenElevationDegrees: Float = Cinema.defaultScreenElevation {
        didSet {
            guard screenElevationDegrees != oldValue else { return }
            save()
            reelevateScreen()
        }
    }
    static let defaultScreenElevation: Float = 12
    static let screenElevationRange: ClosedRange<Float> = 0 ... 35
    /// The distances the grab bar can take the screen to (the slider's are narrower).
    static let screenDistanceRange: ClosedRange<Float> = 2 ... 80
    @ObservationIgnored private var draggingScreen = false
    /// Where the grab bar is taking the screen; `update` eases toward it.
    @ObservationIgnored private var screenTarget: simd_float4x4?
    /// The screen's up, chosen when it's placed (see `screenUp(for:)`).
    @ObservationIgnored private var screenUp = SIMD3<Float>(0, 1, 0)
    /// How much of the view the screen's width takes, in degrees.
    var screenWidthDegrees: Float = 55 {
        didSet { if !resizingScreen { save() } }
    }
    /// True while the screen's side edges are being dragged: saved when they let go.
    @ObservationIgnored private var resizingScreen = false

    /// Resizes the Big Screen from its edges, keeping its distance. Not saved
    /// per step (a defaults write mid-playback stalls the main thread);
    /// `hudPlacementSettled` saves once the wearer lets go.
    func resizeScreen(toWidth width: Float) {
        guard width.isFinite, screenDistance > 0.1 else { return }
        let degrees = 2 * atanf(width / 2 / screenDistance) * 180 / .pi
        resizingScreen = true
        screenWidthDegrees = min(120, max(15, degrees))
        resizingScreen = false
    }
    /// The passthrough filter around the Big Screen (dark by default, as Apple's players
    /// dim the room) and around the HUD (none), from RAVE's catalog, the same list
    /// spatial-ai-character offers. In a shared space (Nexus) it is this module's
    /// preference; the host's own pick is the fallback or an override (`RAVESpacePolicy`).
    var bigScreenFilter = RAVEPassthroughFilter.dark {
        didSet { if bigScreenFilter != oldValue { save() } }
    }
    var hudFilter = RAVEPassthroughFilter.none {
        didSet { if hudFilter != oldValue { save() } }
    }
    /// The tint both modes' Custom filter uses. Saved once a slider rests, not per step:
    /// a write to `HypnosDefaults.store` re-renders every `@AppStorage` view (~40 ms).
    var passthroughTint = RAVEPassthroughTint.neutral {
        didSet {
            guard passthroughTint != oldValue else { return }
            tintSave?.cancel()
            tintSave = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                self?.save()
            }
        }
    }
    @ObservationIgnored private var tintSave: Task<Void, Never>?

    /// The filter a mode shows; the window has none (the space, if open, is only for sound).
    func passthroughFilter(for mode: CinemaMode) -> RAVEPassthroughFilter {
        switch mode {
        // VR uses the Big Screen's: past a 180° picture's edge is the room.
        case .bigScreen, .vr: bigScreenFilter
        case .hud: hudFilter
        default: .none
        }
    }

    func setPassthroughFilter(_ filter: RAVEPassthroughFilter, for mode: CinemaMode) {
        switch mode {
        case .bigScreen, .vr: bigScreenFilter = filter
        case .hud: hudFilter = filter
        default: break
        }
    }

    /// What the room around the space should look like now.
    var surroundings: RAVESpaceSurroundings? {
        passthroughFilter(for: mode).surroundings(custom: passthroughTint)
    }

    /// The film window's centre in the space, from `FilmWindowMarker`.
    @ObservationIgnored var windowPose: simd_float4x4?
    @ObservationIgnored private(set) var headPose: simd_float4x4?
    /// Where the room is centred: the head, smoothed.
    @ObservationIgnored private(set) var listener: SIMD3<Float>?
    /// The film room's pose for `FilmStageView(roomPose:)`.
    @ObservationIgnored private(set) var roomPose: simd_float4x4?
    @ObservationIgnored private var arSession: ARKitSession?
    @ObservationIgnored private var worldTracking: WorldTrackingProvider?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Head tracking's health, for the log and for restarting it: a room change
    /// (ARKit moves the world origin as the headset relocalizes) once left the
    /// HUD invisible on walking back into the room with its window (2026-11-19).
    @ObservationIgnored private var trackingEvents: Task<Void, Never>?
    @ObservationIgnored private var headPoseMissingSince: CFTimeInterval?
    @ObservationIgnored private var lastTrackedHead: Transform?
    @ObservationIgnored private(set) var lastHeadPoseJump: CFTimeInterval?
    @ObservationIgnored private var trackingRestarts: [CFTimeInterval] = []

    private let logger = DebugLogger(subsystem: "com.illixion.hypnos", category: "Cinema")
    private static let defaultsKey = "filmPlayer.cinema"
    /// Seconds the room takes to follow the head's position.
    private static let followSeconds: Float = 1.5

    private struct Settings: Codable {
        var screenDistance: Float
        var screenWidthDegrees: Float
        /// Still written (true when the Big Screen has a filter) so an older build reads it.
        var dimsSurroundings: Bool
        /// Optional: settings saved before them take `dimsSurroundings` (dark or none) and none.
        var bigScreenFilter: String?
        var hudFilter: String?
        var passthroughTint: RAVEPassthroughTint?
        /// Optional: settings saved before it existed decode as off. Still
        /// written (true for `.always`) so an older build reads a sensible value.
        var headLocked: Bool?
        /// Optional: settings saved before it existed take `headLocked`.
        var headLockedMode: String?
        /// Optional: settings saved before it existed decode as full.
        var hudStabilization: Float?
        /// Optional: where the wearer left the HUD; before, it opened at home.
        var hudOffset: [Float]?
        var hudWidth: Float?
        /// Optional: settings saved before it existed decode as off.
        var motionParallax: Bool?
        /// Optional: settings saved before it existed take the default.
        var screenElevationDegrees: Float?
    }

    private init() {
        if let data = HypnosDefaults.store.data(forKey: Self.defaultsKey),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            screenDistance = settings.screenDistance
            screenWidthDegrees = settings.screenWidthDegrees
            bigScreenFilter = settings.bigScreenFilter.flatMap(RAVEPassthroughFilter.init(rawValue:))
                ?? (settings.dimsSurroundings ? .dark : .none)
            hudFilter = settings.hudFilter.flatMap(RAVEPassthroughFilter.init(rawValue:)) ?? .none
            passthroughTint = settings.passthroughTint?.clamped ?? .neutral
            headLockedMode = settings.headLockedMode.flatMap(RAVEHeadLockedSound.init(rawValue:))
                ?? ((settings.headLocked ?? false) ? .always : .off)
            hudStabilization = min(1, max(0, settings.hudStabilization ?? 1))
            motionParallax = settings.motionParallax ?? false
            screenElevationDegrees = min(Self.screenElevationRange.upperBound,
                                         max(Self.screenElevationRange.lowerBound, settings.screenElevationDegrees ?? Self.defaultScreenElevation))
            if let offset = settings.hudOffset, offset.count == 3,
               let width = settings.hudWidth, width.isFinite {
                hudWidth = min(4, max(0.25, width))
                hudOffset = HUDFraming.clamp(offset: SIMD3(offset[0], offset[1], offset[2]),
                                             requestedWidth: hudWidth, aspect: hudAspect)
            }
        }
        RAVEMediaPolicy.headLockedSound = headLockedMode
    }

    private func save() {
        let settings = Settings(screenDistance: screenDistance, screenWidthDegrees: screenWidthDegrees,
                                dimsSurroundings: bigScreenFilter != .none,
                                bigScreenFilter: bigScreenFilter.rawValue, hudFilter: hudFilter.rawValue,
                                passthroughTint: passthroughTint, headLocked: headLocked,
                                headLockedMode: headLockedMode.rawValue,
                                hudStabilization: hudStabilization,
                                hudOffset: [hudOffset.x, hudOffset.y, hudOffset.z], hudWidth: hudWidth,
                                motionParallax: motionParallax, screenElevationDegrees: screenElevationDegrees)
        if let data = try? JSONEncoder().encode(settings) {
            HypnosDefaults.store.set(data, forKey: Self.defaultsKey)
        }
    }

    /// The screen's width in metres at its distance.
    var screenWidth: Float { 2 * screenDistance * tanf(screenWidthDegrees * .pi / 360) }

    func mode(for owner: CinemaOwner) -> CinemaMode { self.owner == owner ? mode : .window }

    /// The owner's picture is in the HUD, so its window shows nothing at all:
    /// no picture, no card, no window bar, nothing to look at or pinch. It
    /// stays open (its player, progress reporting and skip segments live
    /// there) and comes back as it was with Window. It used to show a card
    /// whose Place in Front of Me did nothing to the HUD; Recenter and Window
    /// are on the HUD and on the forearm remote instead (user, 2026-11-14).
    /// Big Screen keeps the window: its controls are there.
    func windowVanishes(for owner: CinemaOwner) -> Bool {
        // A VR video's HUD turns the sphere with the head; the window keeps
        // the controls, as in VR.
        mode(for: owner) == .hud && !(self.owner == owner && presentsVR)
    }

    /// The owner's picture is on the big screen, so its window shows the card.
    func showsScreen(for owner: CinemaOwner) -> Bool { self.owner == owner && screenAttached }

    /// A video window keeps its picture hidden for as long as Big Screen is
    /// chosen, through a renderer switch or the next episode, so it never
    /// flashes back into the window between players.
    func hidesPicture(for owner: CinemaOwner) -> Bool {
        guard self.owner == owner else { return false }
        if case .video = owner { return mode.showsPicture }
        return screenAttached
    }

    /// The film's object audio plays in the space rather than its window.
    var hostsFilmSound: Bool { isOpen && owner == .film }

    private var needsSpace: Bool {
        switch owner {
        case .film: mode != .window || headLocked
        case .video: mode.showsPicture
        case nil: false
        }
    }

    // MARK: Choosing

    func setMode(_ newMode: CinemaMode, for owner: CinemaOwner,
                 open: OpenImmersiveSpaceAction, dismiss: DismissImmersiveSpaceAction) async {
        claim(owner)
        guard newMode != mode else { return }
        logger.info("Cinema: \(self.mode.rawValue, privacy: .public) → \(newMode.rawValue, privacy: .public)")
        // The window takes the picture back before anything closes.
        if !newMode.showsPicture { screenAttached = false }
        mode = newMode
        if newMode == .bigScreen, let headPose { placeScreen(facing: headPose) }
        screenVRFormat = vrFormat(for: owner)
        if newMode == .vr { vrPose = nil; placeVRInFront() }
        logVRPresentation()
        await sync(open: open, dismiss: dismiss)
    }

    /// `setMode` for a host that owns the space (Nexus): nothing of SwiftUI's to pass.
    func setMode(_ newMode: CinemaMode, for owner: CinemaOwner) async {
        claim(owner)
        guard newMode != mode else { return }
        logger.info("Cinema: \(self.mode.rawValue, privacy: .public) → \(newMode.rawValue, privacy: .public)")
        if !newMode.showsPicture { screenAttached = false }
        mode = newMode
        if newMode == .bigScreen, let headPose { placeScreen(facing: headPose) }
        screenVRFormat = vrFormat(for: owner)
        if newMode == .vr { vrPose = nil; placeVRInFront() }
        await sync(open: nil, dismiss: nil)
    }

    /// What a player in the HUD should sound like.
    enum HUDSound: String {
        /// AVPlayer's own choice, which follows the picture's `VideoPlayerComponent`.
        case automatic
        /// Head-locked surround: spatial, but it turns with the head.
        case fixed
        /// Head-locked stereo or mono: not spatialized at all, as in the window.
        case bypassed
        /// A stereo picture (AI 3D, live 3D) is drawn from a plane, not a
        /// `VideoPlayerComponent`, so `.automatic` has nothing to follow and
        /// the sound stays anchored to the window's scene (whose picture is
        /// hidden). Head-tracked with an automatic anchor leaves that scene.
        case headTracked
    }

    /// Head-locked stereo and mono play unspatialized, exactly as they do in
    /// the window (`RAVEMediaPolicy.headLockedSound`): `.fixed` still
    /// virtualizes stereo as a pair of speakers in front of the head, which is
    /// the "spatialized stereo" the HUD used to play. Only surround, or stereo
    /// the user has asked to spatialize, goes `.fixed`. Audio not probed yet
    /// counts as stereo, as the policy does.
    func hudSound(for player: AVPlayer) -> HUDSound {
        // Big Screen's player is rendered by an immersive VideoPlayerComponent
        // (or a stereo plane), so its audio must follow that scene rather than
        // the hidden source window. The component owns the screen's spatial anchor.
        guard headLocked(for: player) else {
            return mode == .bigScreen || screenStereo != nil ? .headTracked : .automatic
        }
        return player.spatialAudioIsMultichannel == true || RAVEMediaPolicy.spatializeStereo ? .fixed : .bypassed
    }

    /// Whether `player` already plays the HUD's sound.
    func hudSoundApplied(to player: AVPlayer) -> Bool {
        let experience = player.intendedSpatialAudioExperience
        switch hudSound(for: player) {
        case .automatic: return experience is AutomaticSpatialAudio
        case .fixed: return experience is FixedSpatialAudio
        case .bypassed: return experience is BypassedSpatialAudio
        case .headTracked: return experience is HeadTrackedSpatialAudio
        }
    }

    /// The sound a player in the HUD plays with (`hudSound(for:)`). Cheap when
    /// already right, so it can run every tick, which is also what picks up
    /// the audio probe's answer once it arrives.
    func applyHUDSound(to player: AVPlayer) {
        let sound = hudSound(for: player)
        // Stereo may only be upmixed and spatialized when it isn't head-locked.
        // Checked apart from the experience, which the window's policy may
        // already have set to the same thing.
        let formats: AVAudioSpatializationFormats = sound == .bypassed ? .multichannel : .monoStereoAndMultichannel
        if let item = player.currentItem, item.allowedAudioSpatializationFormats != formats {
            item.allowedAudioSpatializationFormats = formats
        }
        guard !hudSoundApplied(to: player) else { return }
        switch sound {
        case .automatic: player.intendedSpatialAudioExperience = AutomaticSpatialAudio.automatic
        case .fixed: player.intendedSpatialAudioExperience = .fixed(soundStageSize: .automatic)
        case .bypassed: player.intendedSpatialAudioExperience = .bypassed
        case .headTracked: player.intendedSpatialAudioExperience = .headTracked(.automatic, soundStageSize: .automatic)
        }
        logger.info("Cinema: HUD sound \(sound.rawValue, privacy: .public)")
    }

    /// Sets the mode without touching the space: the Settings page's picker,
    /// where there is no space to open. A film that holds the space for its
    /// head-locked sound keeps it until the next time the cinema syncs.
    func applyHeadLockedMode(_ newMode: RAVEHeadLockedSound) {
        guard headLockedMode != newMode else { return }
        headLockedMode = newMode
        save()
        RAVEMediaPolicy.headLockedSound = newMode
        logger.info("Cinema: head-locked sound \(newMode.rawValue, privacy: .public)")
    }

    func setHeadLockedMode(_ newMode: RAVEHeadLockedSound, for owner: CinemaOwner,
                           open: OpenImmersiveSpaceAction, dismiss: DismissImmersiveSpaceAction) async {
        applyHeadLockedMode(newMode)
        // Only the film's sound needs the space for it.
        guard owner == .film else { return }
        if self.owner != .film {
            guard headLocked else { return }
            claim(.film)
        }
        await sync(open: open, dismiss: dismiss)
    }

    /// A video window lends the player its picture plays on (nil while it
    /// has none, such as during a renderer switch).
    /// The screen keeps showing the last player's picture until the next
    /// one is lent, so an episode change doesn't blank it.
    func setScreenPlayer(_ player: AVPlayer?, for owner: CinemaOwner) {
        guard self.owner == owner, screenPlayer !== player else { return }
        screenPlayer = player
    }

    /// A video window says what VR its video is (nil when it isn't), so its
    /// menu offers VR and the sphere knows how to draw it.
    func setVRFormat(_ format: VRFormat?, for window: ObjectIdentifier) {
        if vrFormats[window] != format { vrFormats[window] = format }
        if owner == .video(window), screenVRFormat != format { screenVRFormat = format }
    }

    func vrFormat(for owner: CinemaOwner) -> VRFormat? {
        guard case .video(let window) = owner else { return nil }
        return vrFormats[window]
    }

    /// Centres the VR sphere on the head, its middle straight ahead.
    func placeVRInFront() {
        guard let headPose else { return }
        let position = headPose.columns.3.xyz
        let look = -headPose.columns.2.xyz
        let forward = Self.horizontal(look) ?? SIMD3(0, 0, -1)
        // The sphere's middle is its -Z.
        let back = -forward
        let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), back))
        let up = simd_cross(back, right)
        vrPose = simd_float4x4(SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(position, 1))
        logger.info("Cinema: VR sphere centred on the head")
    }

    /// A video window lends its stereo engine's picture (nil to go back to
    /// its player's).
    func setScreenStereo(_ engine: Pseudo3DStereoEngine?, for owner: CinemaOwner) {
        guard self.owner == owner, screenStereo !== engine else { return }
        screenStereo = engine
    }

    /// Nil when the picture draws its own (a stereo picture's are in it).
    func setSubtitles(_ subtitles: CinemaSubtitles?, for owner: CinemaOwner) {
        guard self.owner == owner else { return }
        screenSubtitles = subtitles
    }

    /// The owner's window closed: the space closes with it.
    func release(_ owner: CinemaOwner, dismiss: DismissImmersiveSpaceAction) async {
        guard self.owner == owner else { return }
        resetOwner()
        if isOpen { await closeSpace(dismiss) }
    }

    /// Says why Big Screen can't be had for this video and goes back to the window.
    func fail(_ reason: String, for owner: CinemaOwner, dismiss: DismissImmersiveSpaceAction) async {
        guard self.owner == owner else { return }
        logger.info("Cinema: \(reason, privacy: .public)")
        status = reason
        mode = .window
        screenAttached = false
        screenPlayer = nil
        screenStereo = nil
        if !needsSpace, isOpen { await closeSpace(dismiss) }
    }

    private func claim(_ owner: CinemaOwner) {
        guard self.owner != owner else { return }
        if self.owner != nil { logger.info("Cinema: another player takes the space") }
        resetOwner()
        self.owner = owner
    }

    private func resetOwner() {
        owner = nil
        mode = .window
        screenAttached = false
        screenPlayer = nil
        screenStereo = nil
        screenSubtitles = nil
        hudVideoModel = nil
        hudControlsView = nil
        hudCloseAction = nil
        hudPrompt = nil
        screenPose = nil
        screenTarget = nil
    }

    private func sync(open: OpenImmersiveSpaceAction?, dismiss: DismissImmersiveSpaceAction?) async {
        guard needsSpace else {
            if isOpen { await closeSpace(dismiss) }
            return
        }
        guard !isOpen else { return }
        status = "Opening"
        if let spaceHost {
            // The host's space is one space for every module: nothing to close first.
            if await !spaceHost.joinCinemaSpace() { fallBackToWindow("Failed to open") }
            return
        }
        // One immersive space at a time: Spatial 3D closes first (a no-op
        // when none is open).
        guard let open, let dismiss else { return }
        await dismiss()
        switch await open(id: Self.spaceID) {
        case .opened:
            break
        case .userCancelled:
            logger.info("Cinema: the viewer declined the space")
            fallBackToWindow("Declined")
        case .error:
            logger.error("Cinema: the space failed to open")
            fallBackToWindow("Failed to open")
        @unknown default:
            fallBackToWindow("Failed to open")
        }
    }

    /// Leaves the space: the host's, when there is one, else this app's own.
    private func closeSpace(_ dismiss: DismissImmersiveSpaceAction?) async {
        if let spaceHost { await spaceHost.leaveCinemaSpace() } else { await dismiss?() }
    }

    /// The HUD's close button: the owner's window closed, so the space follows.
    func releaseFromSpace(_ owner: CinemaOwner) async {
        guard self.owner == owner else { return }
        resetOwner()
        guard isOpen else { return }
        if let spaceHost { await spaceHost.leaveCinemaSpace() } else { await viewActions?.dismiss() }
    }

    /// The HUD's utilities button: back to the window.
    func returnToWindow(_ owner: CinemaOwner) async {
        if let spaceHost {
            claim(owner)
            guard mode != .window else { return }
            logger.info("Cinema: \(self.mode.rawValue, privacy: .public) → window")
            screenAttached = false
            mode = .window
            if !needsSpace, isOpen { await spaceHost.leaveCinemaSpace() }
        } else if let actions = viewActions {
            await setMode(.window, for: owner, open: actions.open, dismiss: actions.dismiss)
        }
    }

    private func fallBackToWindow(_ reason: String) {
        mode = .window
        screenAttached = false
        status = reason
    }

    /// Puts the screen straight ahead of the head's current heading.
    func placeScreenInFront() {
        guard let headPose else { return }
        placeScreen(facing: headPose)
    }

    // MARK: The space's lifecycle (CinemaSpaceView)

    func spaceAppeared(actions: (open: OpenImmersiveSpaceAction, dismiss: DismissImmersiveSpaceAction)? = nil) {
        viewActions = actions
        isOpen = true
        status = "Waiting for head tracking"
        // The space's origin is the floor at the wearer's feet: ear height
        // until the head is tracked.
        roomPose = Self.pose(at: SIMD3(0, 1.5, 0), forward: SIMD3(0, 0, -1), fallback: SIMD3(0, 0, -1))
        startHeadTracking()
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            var last = CACurrentMediaTime()
            while !Task.isCancelled {
                let now = CACurrentMediaTime()
                self?.update(dt: Float(now - last))
                last = now
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// A fresh ARKit session for the head's pose, with its events logged.
    private func startHeadTracking() {
        trackingEvents?.cancel()
        arSession?.stop()
        let session = ARKitSession()
        let tracking = WorldTrackingProvider()
        arSession = session
        worldTracking = tracking
        headPoseMissingSince = nil
        lastTrackedHead = nil
        trackingEvents = Task { @MainActor [weak self] in
            for await event in session.events {
                guard let self, self.arSession === session else { return }
                switch event {
                case .dataProviderStateChanged(_, let newState, let error):
                    self.logger.notice("Cinema: head tracking \(String(describing: newState), privacy: .public)\(error.map { ", error \($0.logCode)" } ?? "", privacy: .public)")
                case .authorizationChanged(let type, let status):
                    self.logger.notice("Cinema: \(String(describing: type), privacy: .public) authorization \(String(describing: status), privacy: .public)")
                @unknown default:
                    self.logger.notice("Cinema: head tracking event \(String(describing: event), privacy: .public)")
                }
            }
        }
        Task {
            do {
                try await session.run([tracking])
            } catch {
                logger.error("Cinema: head tracking failed: \(error.localizedDescription, privacy: .public)")
                status = "No head tracking"
            }
        }
    }

    /// Notes when the head's pose goes missing or comes back, and how far it
    /// jumped (a relocalization moves the origin by metres); restarts tracking
    /// that stopped while the space is open, at most three times a minute.
    private func noteHeadPose(_ head: Transform?, state: DataProviderState?, tracked: Bool?) {
        let now = CACurrentMediaTime()
        guard let head else {
            if headPoseMissingSince == nil {
                headPoseMissingSince = now
                logger.notice("Cinema: head pose lost (tracking \(state.map { String(describing: $0) } ?? "none", privacy: .public), anchor tracked \(tracked.map(String.init) ?? "none", privacy: .public), mode \(self.mode.rawValue, privacy: .public))")
            } else if let since = headPoseMissingSince, now - since > 2, state != .running, state != .initialized {
                trackingRestarts.removeAll { now - $0 > 60 }
                guard trackingRestarts.count < 3 else { return }
                trackingRestarts.append(now)
                logger.notice("Cinema: head tracking \(state.map { String(describing: $0) } ?? "gone", privacy: .public) for 2 s, restarting it")
                startHeadTracking()
            }
            return
        }
        if let since = headPoseMissingSince {
            logger.notice("Cinema: head pose back after \(Int((now - since) * 1000), privacy: .public) ms")
            headPoseMissingSince = nil
        }
        if let last = lastTrackedHead, CinemaHUDFollow.isPoseJump(from: last, to: head) {
            lastHeadPoseJump = now
            let distance = simd_distance(last.translation, head.translation)
            logger.notice("Cinema: head pose discontinuity (\(String(format: "%.2f", distance), privacy: .public) m translation), mode \(self.mode.rawValue, privacy: .public)")
            ForearmSleeve.shared.resetPoseHistory()
        }
        lastTrackedHead = head
    }

    func spaceDisappeared() {
        viewActions = nil
        logger.info("Cinema: space closed")
        loop?.cancel()
        loop = nil
        trackingEvents?.cancel()
        trackingEvents = nil
        arSession?.stop()
        arSession = nil
        worldTracking = nil
        isOpen = false
        // Closed from outside (the Digital Crown): every player is back in its window.
        mode = .window
        screenAttached = false
        screenPlayer = nil
        if owner == .film && headLocked { owner = nil }
        headPose = nil
        listener = nil
        roomPose = nil
        windowPose = nil
        screenPose = nil
        screenTarget = nil
        status = "Closed"
    }

    func noteScreenAttached(_ attached: Bool) {
        if screenAttached != attached { screenAttached = attached }
    }

    func noteScreenTap() { screenTaps += 1 }

    // MARK: Per-frame placement

    /// The device's pose now, for the HUD's per-frame follow.
    func hudDevicePose() -> simd_float4x4? {
        hudDeviceAnchor(at: CACurrentMediaTime())?.originFromAnchorTransform
    }

    func hudDeviceAnchor(at time: TimeInterval) -> DeviceAnchor? {
        guard let tracking = worldTracking, tracking.state == .running,
              let anchor = tracking.queryDeviceAnchor(atTimestamp: time), anchor.isTracked else { return nil }
        return anchor
    }

    private func update(dt: Float) {
        let anchor = worldTracking?.state == .running
            ? worldTracking?.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()) : nil
        guard let tracking = worldTracking, tracking.state == .running, let anchor, anchor.isTracked else {
            noteHeadPose(nil, state: worldTracking?.state, tracked: anchor?.isTracked)
            return
        }
        let head = anchor.originFromAnchorTransform
        let pose = Transform(rotation: simd_quatf(head), translation: head.columns.3.xyz)
        noteHeadPose(pose, state: tracking.state, tracked: true)
        if headPose == nil { status = "Tracking" }
        headPose = head
        if mode == .bigScreen, screenPose == nil { placeScreen(facing: head) }
        if mode == .vr, vrPose == nil { placeVRInFront() }
        easeScreen(dt: dt)
        updateParallax(head: head, dt: dt)

        if headLocked {
            // The head's own pose: −z where it looks, so the room turns with it.
            roomPose = head
            listener = head.columns.3.xyz
            return
        }
        let position = head.columns.3.xyz
        if mode == .hud {
            // Keep the film's object stage facing the HUD as the wearer moves.
            let direction = simd_make_float3(head * SIMD4(hudOffset, 0))
            listener = position
            roomPose = Self.pose(at: position, forward: direction, fallback: -head.columns.2.xyz)
            return
        }
        let k = 1 - expf(-max(dt, 0) / Self.followSeconds)
        let centre = listener.map { $0 + (position - $0) * k } ?? position
        listener = centre
        let target = mode == .bigScreen ? screenPose?.columns.3.xyz : windowPose?.columns.3.xyz
        let fallback = -head.columns.2.xyz
        roomPose = Self.pose(at: centre, forward: target.map { $0 - centre } ?? fallback, fallback: fallback)
    }

    // MARK: Motion parallax

    /// Tells the Big Screen's AI 3D picture where the head is, sideways, so
    /// each eye is drawn from where it now is: the background follows the
    /// head by its disparity over the eye spacing, which is what a scene
    /// behind a window does. Without it a baked stereo picture turns with the
    /// wearer (measured 2026-11-16: 24 % of a head movement at the shipped
    /// strength, 35 % at 1.5×).
    ///
    /// Sideways only: the warp shifts along rows, and so do its outline
    /// layers. The offset is taken from where the head has lately been, not
    /// from the screen's centre line, so someone sitting off to one side gets
    /// the same range as someone in the middle, and a settled head always
    /// comes back to the picture as it was made; and it is limited
    /// (`Pseudo3DStereoEngine.viewerOffsetReach`), since the strip a near
    /// outline uncovers grows with it. A frame is drawn up to 40 ms before it
    /// shows, so the head is taken a little ahead of where it is.
    private func updateParallax(head: simd_float4x4, dt: Float) {
        guard motionParallax, mode == .bigScreen, screenAttached, let engine = screenStereo, let screenPose,
              dt > 0, dt < 0.5 else {
            endParallax()
            return
        }
        if parallaxEngine !== engine { endParallax() }
        parallaxEngine = engine
        // The screen's +x is the wearer's right (its z faces them).
        let lateral = simd_dot(head.columns.3.xyz - screenPose.columns.3.xyz, screenPose.columns.0.xyz)
        guard let last = parallaxLateral, let rest = parallaxRest else {
            parallaxLateral = lateral
            parallaxRest = lateral
            parallaxVelocity = 0
            return
        }
        let settle = DebugTunables.number("cinema.parallax.settleSeconds", Float(4), range: 0.5...30, step: 0.5,
                                          label: "Parallax: seconds for a moved head to become the new rest")
        let lead = DebugTunables.number("cinema.parallax.leadSeconds", Float(0.05), range: 0...0.2, step: 0.01,
                                        label: "Parallax: how far ahead the head is predicted")
        let gain = DebugTunables.number("cinema.parallax.gain", Float(1), range: 0...2, step: 0.05,
                                        label: "Parallax: gain (1 = what a real window would show)")
        let velocity = parallaxVelocity + ((lateral - last) / dt - parallaxVelocity) * (1 - expf(-dt / 0.08))
        let newRest = rest + (lateral - rest) * (1 - expf(-dt / max(settle, 0.1)))
        parallaxLateral = lateral
        parallaxVelocity = velocity
        parallaxRest = newRest
        let halfEyeSpacing: Float = 0.0315
        let raw = (lateral + velocity * lead - newRest) / halfEyeSpacing * gain
        // Eases into the limit instead of stopping dead at it.
        let reach = Pseudo3DStereoEngine.viewerOffsetReach
        let offset = reach * tanhf(raw / reach)
        parallaxOffset = offset
        engine.setViewerOffset(offset)
    }

    private func endParallax() {
        parallaxEngine?.setViewerOffset(nil)
        parallaxEngine = nil
        parallaxLateral = nil
        parallaxRest = nil
        parallaxVelocity = 0
        parallaxOffset = nil
    }

    /// For the debug readout: the offset last sent, in half eye spacings.
    @ObservationIgnored private(set) var parallaxOffset: Float?
    @ObservationIgnored private weak var parallaxEngine: Pseudo3DStereoEngine?
    @ObservationIgnored private var parallaxLateral: Float?
    @ObservationIgnored private var parallaxRest: Float?
    @ObservationIgnored private var parallaxVelocity: Float = 0

    private func placeScreen(facing head: simd_float4x4) {
        let position = head.columns.3.xyz
        screenUp = Self.screenUp(for: head)
        // Upright, the screen goes level at eye height wherever the head
        // looks; lying back, it goes where the eyes look, tilted to face them.
        let look = -head.columns.2.xyz
        let upright = screenUp.y > 0.99
        var forward = upright ? (Self.horizontal(look) ?? look) : simd_normalize(look)
        if upright {
            // Raised like a cinema screen's: the distance stays the distance, the
            // direction tips up, and the pose below turns the screen to face the head.
            let elevation = screenElevationDegrees * .pi / 180
            forward = simd_normalize(forward * cosf(elevation) + SIMD3<Float>(0, sinf(elevation), 0))
        }
        screenTarget = nil
        screenPose = placedPose(at: position + forward * screenDistance, head: position)
        logger.info("Cinema: screen placed \(self.screenDistance, format: .fixed(precision: 1), privacy: .public) m ahead, \(self.screenWidth, format: .fixed(precision: 1), privacy: .public) m wide, upright \(self.screenUp.y > 0.99, privacy: .public)")
    }

    /// The screen's up: the room's while the head is roughly upright, the
    /// head's own when it leans back past ~45° (lying down), so the picture
    /// stays the right way up to the eyes.
    private static func screenUp(for head: simd_float4x4) -> SIMD3<Float> {
        let headUp = simd_normalize(head.columns.1.xyz)
        return headUp.y > 0.7 ? SIMD3(0, 1, 0) : headUp
    }

    /// Moves the screen nearer or further by the grab bar, like pulling a real screen
    /// toward you or pushing it away: only the hand's travel along the line from the head
    /// to the screen counts, so sideways or vertical jitter can't swing its heading or
    /// height, and the same hand movement always gives the same change of distance.
    /// visionOS already scales an indirect drag by the target's distance, so the travel
    /// (times `cinema.dragDistanceGain`) is metres of screen distance as it is. Kept
    /// within `screenDistanceRange`; the screen eases toward it each frame
    /// (`dragEaseSeconds`) and keeps its angular size.
    /// - Parameters:
    ///   - start: the screen's centre when the drag began.
    ///   - movement: the hand's travel since then, in the space's metres.
    func dragScreen(from start: SIMD3<Float>, by movement: SIMD3<Float>) {
        guard let head = headPose?.columns.3.xyz else { return }
        let toStart = start - head
        let startDistance = simd_length(toStart)
        guard startDistance > 0.1 else { return }
        let line = toStart / startDistance
        let gain = DebugTunables.number("cinema.dragDistanceGain", Float(1), range: 0.1 ... 5, step: 0.05,
                                        label: "Big Screen grab bar: distance per metre of hand travel")
        let along = simd_dot(movement, line) * gain
        let distance = min(max(startDistance + along, Self.screenDistanceRange.lowerBound), Self.screenDistanceRange.upperBound)
        screenTarget = placedPose(at: head + line * distance, head: head)
        draggingScreen = true
        screenDistance = distance
        draggingScreen = false
        let now = CACurrentMediaTime()
        if now - lastDragLog > 0.25 {
            lastDragLog = now
            logger.info("Cinema: drag hand \(movement.x, format: .fixed(precision: 2), privacy: .public) \(movement.y, format: .fixed(precision: 2), privacy: .public) \(movement.z, format: .fixed(precision: 2), privacy: .public) m, along \(along, format: .fixed(precision: 2), privacy: .public) m, distance \(distance, format: .fixed(precision: 1), privacy: .public) m")
        }
    }
    @ObservationIgnored private var lastDragLog: CFTimeInterval = 0

    /// How long the screen takes to catch up with the grab bar (time constant).
    private static let dragEaseSeconds: Float = 0.12

    /// Eases the screen toward the grab bar's target.
    private func easeScreen(dt: Float) {
        guard let target = screenTarget else { return }
        guard let current = screenPose else { screenPose = target; screenTarget = nil; return }
        let k = 1 - expf(-max(dt, 0) / Self.dragEaseSeconds)
        let from = current.columns.3.xyz, to = target.columns.3.xyz
        let rotation = simd_slerp(simd_quatf(current), simd_quatf(target), k)
        var pose = simd_float4x4(rotation)
        pose.columns.3 = SIMD4(from + (to - from) * k, 1)
        screenPose = pose
        if simd_distance(from, to) < 0.002 { screenPose = target; screenTarget = nil }
    }

    /// A changed elevation tips an upright screen up or down along its own heading, at
    /// its own distance.
    private func reelevateScreen() {
        guard mode == .bigScreen, screenUp.y > 0.99, let screenPose, let head = headPose?.columns.3.xyz else { return }
        let toScreen = screenPose.columns.3.xyz - head
        guard let heading = Self.horizontal(toScreen) else { return }
        let elevation = screenElevationDegrees * .pi / 180
        let direction = simd_normalize(heading * cosf(elevation) + SIMD3<Float>(0, sinf(elevation), 0))
        screenTarget = placedPose(at: head + direction * screenDistance, head: head)
    }

    /// A changed distance moves the screen along its own heading from the listener.
    private func refitScreen() {
        guard let screenPose, let centre = listener else { return }
        screenTarget = nil
        let forward = simd_normalize(-screenPose.columns.2.xyz)
        var position = centre + forward * screenDistance
        if screenUp.y > 0.99, abs(forward.y) < 1e-3 { position.y = screenPose.columns.3.y }
        var pose = screenPose
        pose.columns.3 = SIMD4(position, 1)
        self.screenPose = pose
    }

    /// The screen's pose at `position` for a head at `head`. Upright, the screen stands
    /// straight up like a cinema's, turned to the head's side of it but never tipped
    /// toward it, however high it hangs; lying back, it faces the head squarely.
    private func placedPose(at position: SIMD3<Float>, head: SIMD3<Float>) -> simd_float4x4 {
        let eye = screenUp.y > 0.99 ? SIMD3(head.x, position.y, head.z) : head
        return Self.pose(at: position, facing: eye, up: screenUp)
    }

    /// A pose at `position` whose +z points at `eye`, with +y as near `up` as that allows.
    private static func pose(at position: SIMD3<Float>, facing eye: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let toEye = eye - position
        guard simd_length(toEye) > 1e-3 else { return pose(at: position, forward: -up, fallback: SIMD3(0, 0, -1)) }
        let z = simd_normalize(toEye)
        var x = simd_cross(up, z)
        if simd_length(x) < 1e-3 { x = simd_cross(SIMD3(0, 0, 1), z) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        return simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(position, 1)))
    }

    /// A pose at `position` whose −z points along `forward` (level), +y up.
    private static func pose(at position: SIMD3<Float>, forward: SIMD3<Float>, fallback: SIMD3<Float>) -> simd_float4x4 {
        let f = horizontal(forward) ?? horizontal(fallback) ?? SIMD3(0, 0, -1)
        let yaw = atan2f(-f.x, -f.z)
        var pose = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        pose.columns.3 = SIMD4(position, 1)
        return pose
    }

    private static func horizontal(_ v: SIMD3<Float>) -> SIMD3<Float>? {
        let flat = SIMD3(v.x, 0, v.z)
        let length = simd_length(flat)
        return length > 1e-3 ? flat / length : nil
    }
}

extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

// MARK: - HUD follow

/// Smooths the device pose in Cinema's rendered scene coordinates. Older
/// systems use ARKit motion relative to a captured RealityKit head anchor.
@MainActor
final class CinemaHUDFollow {
    /// Time constants in seconds. Horizontal follow stays tighter than vertical and rotation.
    private let rotationSeconds: Float = 0.15
    private let verticalSeconds: Float = 0.2
    private let horizontalSeconds: Float = 0.08
    private let trackingGrace: TimeInterval = 0.25
    private static let logger = DebugLogger(subsystem: "com.illixion.hypnos", category: "Cinema")

    private let head = Entity()
    private let sceneCoordinates = CinemaHUDSceneCoordinates()
    private weak var liveAnchor: AnchorEntity?
    private var fixedAnchor: AnchorEntity?
    private var subscription: (any Cancellable)?
    private weak var subscribedScene: RealityKit.Scene?
    private var referencePose: Transform?
    private var smoothedPose: Transform?
    private var lastSample: (pose: Transform, time: TimeInterval)?
    private var renderedReadySince: TimeInterval?
    private var attachedAt: TimeInterval = 0
    private var usesLiveAnchorAfterTrackingLoss = false

    init() { head.name = "cinema-hud-follow" }

    func attach(to anchor: AnchorEntity, keeping screen: Entity) {
        if liveAnchor !== anchor {
            detach()
            liveAnchor = anchor
            attachedAt = CACurrentMediaTime()
            anchor.addChild(head)
        }
        for child in Array(head.children) where child !== screen { child.removeFromParent() }
        if screen.parent !== head { head.addChild(screen) }
        guard let scene = anchor.scene, scene !== subscribedScene else { return }
        subscription?.cancel()
        subscribedScene = scene
        subscription = scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            MainActor.assumeIsolated { self?.step(dt: Float(event.deltaTime)) }
        }
    }

    func detach() {
        subscription?.cancel()
        subscription = nil
        subscribedScene = nil
        sceneCoordinates.detach()
        head.removeFromParent()
        liveAnchor = nil
        usesLiveAnchorAfterTrackingLoss = false
        clearReference()
    }

    static func isPoseJump(from previous: Transform, to current: Transform) -> Bool {
        simd_distance(previous.translation, current.translation) > 0.75
            || abs(simd_dot(previous.rotation.vector, current.rotation.vector)) < cos(Float.pi / 18)
    }

    private func step(dt: Float) {
        let cinema = Cinema.shared
        guard cinema.mode == .hud, let liveAnchor, let root = liveAnchor.parent else { return }
        if #available(visionOS 27.0, *) {
            stepInRenderedSpace(dt: dt, root: root, liveAnchor: liveAnchor)
            return
        }
        guard !usesLiveAnchorAfterTrackingLoss else { return }
        // The Cinema loop and the renderer sample independently. Honor a jump
        // seen by either, including while RealityKit wasn't stepping the HUD.
        if let jump = cinema.lastHeadPoseJump, jump >= attachedAt {
            useLiveAnchorAfterTrackingLoss()
            return
        }
        if cinema.hudStabilization == 0 {
            clearReference()
            return
        }
        // Hold through a transient gap. A broken tracking timeline invalidates
        // the relationship between the fixed RealityKit anchor and ARKit poses.
        let now = CACurrentMediaTime()
        guard let matrix = cinema.hudDevicePose() else {
            if let lastSample, now - lastSample.time > trackingGrace { useLiveAnchorAfterTrackingLoss() }
            return
        }
        let target = Transform(rotation: simd_quatf(matrix), translation: matrix.columns.3.xyz)
        if let lastSample,
           now - lastSample.time > trackingGrace
            || Self.isPoseJump(from: lastSample.pose, to: target) {
            useLiveAnchorAfterTrackingLoss()
            return
        }
        lastSample = (target, now)

        guard let fixedAnchor else {
            let anchor = AnchorEntity(.head, trackingMode: .once)
            root.addChild(anchor)
            fixedAnchor = anchor
            return
        }
        guard fixedAnchor.isAnchored else {
            if referencePose != nil { useLiveAnchorAfterTrackingLoss() }
            return
        }
        guard let referencePose, let smoothedPose else {
            referencePose = target
            smoothedPose = target
            fixedAnchor.addChild(head)
            return
        }
        let smoothed = ease(smoothedPose, toward: target, dt: dt)
        self.smoothedPose = smoothed

        let referenceInverse = referencePose.rotation.inverse
        head.transform = Transform(
            rotation: referenceInverse * smoothed.rotation,
            translation: referenceInverse.act(smoothed.translation - referencePose.translation)
        )
    }

    @available(visionOS 27.0, *)
    private func stepInRenderedSpace(dt: Float, root: Entity, liveAnchor: AnchorEntity) {
        let cinema = Cinema.shared
        if cinema.hudStabilization == 0 {
            if head.parent !== liveAnchor || smoothedPose != nil { clearReference() }
            return
        }

        sceneCoordinates.attach(to: root)
        let now = CACurrentMediaTime()
        guard let device = cinema.hudDeviceAnchor(at: now),
              let target = sceneCoordinates.renderedPose(for: device) else {
            if let lastSample, head.parent !== root || now - lastSample.time > trackingGrace {
                if head.parent === root { Self.logger.notice("Cinema: HUD rendered pose unavailable, following live head anchor") }
                clearReference()
            }
            return
        }
        if head.parent !== root {
            // Require a short run of valid poses before handing placement back.
            if renderedReadySince == nil { renderedReadySince = now }
            defer { lastSample = (target, now) }
            guard let readySince = renderedReadySince, now - readySince >= 0.12 else { return }
            head.transform = target
            root.addChild(head)
            smoothedPose = target
            Self.logger.notice("Cinema: HUD follows the converted rendered pose")
            return
        }
        defer { lastSample = (target, now) }
        guard let previous = lastSample, let smoothedPose, dt.isFinite, dt > 0 else { return }
        // A single discontinuous sample can come from a relocalization in
        // progress. A second sample in the new frame confirms the change.
        guard !Self.isPoseJump(from: previous.pose, to: target) else { return }
        let smoothed = ease(smoothedPose, toward: target, dt: min(dt, 0.033))
        self.smoothedPose = smoothed
        head.transform = smoothed
    }

    private func ease(_ pose: Transform, toward target: Transform, dt: Float) -> Transform {
        func blend(_ seconds: Float) -> Float { 1 - expf(-max(dt, 0) / seconds) }
        let horizontal = blend(horizontalSeconds)
        let position = pose.translation + (target.translation - pose.translation)
            * SIMD3(horizontal, blend(verticalSeconds), horizontal)
        let rotation = simd_slerp(pose.rotation, target.rotation, blend(rotationSeconds))
        let limits = Cinema.shared.hudLagLimits
        return Transform(
            rotation: HUDFraming.limit(rotation, toward: target.rotation, by: limits.rotation),
            translation: HUDFraming.limit(position, near: target.translation, by: limits.position)
        )
    }

    private func useLiveAnchorAfterTrackingLoss() {
        // A new one-shot anchor in this presentation can report anchored while
        // the two coordinate frames still disagree. Keep the live head anchor
        // until the next HUD presentation, which starts with a fresh reference.
        usesLiveAnchorAfterTrackingLoss = true
        clearReference()
        Self.logger.notice("Cinema: HUD switched to direct head tracking for this presentation")
    }

    private func clearReference() {
        if let liveAnchor, head.parent !== liveAnchor { liveAnchor.addChild(head) }
        if head.transform != .identity { head.transform = .identity }
        fixedAnchor?.removeFromParent()
        fixedAnchor = nil
        referencePose = nil
        smoothedPose = nil
        lastSample = nil
        renderedReadySince = nil
    }
}

/// The attachment gives Spatial an explicit link from the ARKit world reference
/// to Cinema's RealityKit root. Its view occupies one point and draws nothing.
@MainActor
private final class CinemaHUDSceneCoordinates {
    private var space: GeometryProxyCoordinateSpace3D?
    private var entity: Entity?

    func attach(to root: Entity) {
        if entity?.parent === root { return }
        detach()
        let attachment = Entity()
        attachment.position = [0, 1.2, -0.5]
        attachment.components.set(ViewAttachmentComponent(rootView: CinemaHUDCoordinateView { [weak self, weak attachment] geometry in
            guard let self, let attachment, self.entity === attachment else { return }
            self.space = geometry
        }))
        entity = attachment
        root.addChild(attachment)
    }

    func detach() {
        entity?.removeFromParent()
        entity = nil
        space = nil
    }

    @available(visionOS 27.0, *)
    func renderedPose(for device: DeviceAnchor) -> Transform? {
        guard let space, let entity else { return nil }
        let target = space.anchored(in: .center)
        let source = device.coordinateSpace(correction: .rendered)
        func point(_ position: Point3D) throws -> SIMD3<Double> {
            let p = try target.convert(value: position, from: source)
            return SIMD3(p.x, -p.y, p.z)
        }
        guard let origin = try? point(.zero),
              let x = try? point(Point3D(x: 1, y: 0, z: 0)),
              let y = try? point(Point3D(x: 0, y: 1, z: 0)),
              let z = try? point(Point3D(x: 0, y: 0, z: 1)) else { return nil }
        // SwiftUI uses points and +Y down. Recover metres and the right-handed
        // RealityKit basis from the converted unit vectors.
        let scale = simd_length(x - origin)
        guard scale.isFinite, scale > 0 else { return nil }
        let basis = simd_float3x3(columns: (
            SIMD3<Float>((x - origin) / scale),
            SIMD3<Float>((y - origin) / scale),
            SIMD3<Float>((z - origin) / scale)
        ))
        guard abs(simd_determinant(basis) - 1) < 0.01 else { return nil }
        return Transform(rotation: simd_quatf(basis), translation: entity.position + SIMD3<Float>(origin / scale))
    }
}

private struct CinemaHUDCoordinateView: View {
    let receive: (GeometryProxyCoordinateSpace3D) -> Void

    var body: some View {
        GeometryReader3D { proxy in
            Color.clear.onAppear { receive(proxy.coordinateSpace3D()) }
        }
        .frame(width: 1, height: 1)
        .frame(depth: 1)
    }
}

// MARK: - The space

/// The controls and the window chrome are separate attachments so the
/// grab bar can sit beside the close button without overlapping the strip.
struct CinemaHUDControls: View {
    @Bindable private var cinema = Cinema.shared
    let presentation: RAVEImmersivePlayerPresentation

    var body: some View {
        Group { if let controls = cinema.hudControlsView { controls } }
            .environment(\.raveImmersivePlayerPresentation, presentation)
            .coordinateSpace(name: RAVEImmersivePlayerPresentation.coordinateSpace)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { presentation.controlsSize = $0 }
    }
}

struct CinemaHUDClose: View {
    let closePlayer: () -> Void
    var body: some View {
        Button("Close Player", systemImage: "xmark", action: closePlayer)
            .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
    }
}

struct CinemaHUDUtilities: View {
    let returnToWindow: () -> Void
    @Bindable private var cinema = Cinema.shared
    var body: some View {
        HStack(spacing: 12) {
            Button("Recenter", systemImage: "scope") { cinema.recenterHUD() }
            Button("Window", systemImage: "macwindow", action: returnToWindow)
        }
        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
    }
}

/// The owner's skip button and notices, drawn over the HUD's picture.
struct CinemaHUDPrompt: View {
    private let cinema = Cinema.shared
    var body: some View {
        Group { if let prompt = cinema.hudPrompt { prompt } }
            .animation(.easeInOut(duration: 0.2), value: cinema.hudPrompt == nil)
    }
}

struct CinemaHUDMenuAttachment: View {
    let presentation: RAVEImmersivePlayerPresentation

    var body: some View {
        presentation.content
            .frame(width: 360)
            .fixedSize(horizontal: false, vertical: true)
            .glassBackgroundEffect()
    }
}

/// The cinema space's content: the film's object-audio stage and, for Big
/// Screen, the owner's picture on a screen.
// MARK: - The players' side

/// An entity at the film window's centre whose pose in the cinema space
/// tells the stage where the window is.
struct FilmWindowMarker: View {
    private let cinema = Cinema.shared
    @State private var marker = Entity()

    var body: some View {
        RealityView { content in
            marker.name = "film-window-marker"
            content.add(marker)
        }
        .task(id: cinema.hostsFilmSound) {
            guard cinema.hostsFilmSound else { return }
            while !Task.isCancelled {
                if let pose = marker.transformMatrix(relativeTo: .immersiveSpace) { cinema.windowPose = pose }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// What a player window shows while its picture is on the big screen.
struct CinemaBigScreenCard: View {
    let owner: CinemaOwner
    let onTap: () -> Void
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles.tv").font(.system(size: 44))
            Text(Cinema.shared.screenAttached ? "Playing in \(Cinema.shared.mode.title)" : "Opening \(Cinema.shared.mode.title)…").font(.title2)
            HStack(spacing: 12) {
                Button("Place in Front of Me", systemImage: "scope") { Cinema.shared.placeInFront() }
                Button("Back to Window", systemImage: "macwindow") {
                    Task { await Cinema.shared.setMode(.window, for: owner, open: openImmersiveSpace, dismiss: dismissImmersiveSpace) }
                }
            }
        }
        .padding(32)
        .glassBackgroundEffect()
        .contentShape(.rect)
        .onTapGesture(perform: onTap)
    }
}

/// The owner's cinema modes, head-locked sound and (in the HUD) stabilization: the Cinema half
/// of the unified Sound & Cinema menu (`AudioEQMenu`).
struct CinemaMenuSections: View {
    let owner: CinemaOwner
    /// Big Screen can be had (a video that can reach the AVFoundation renderer).
    var bigScreenAvailable = true
    let close: () -> Void
    private let cinema = Cinema.shared
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace

    /// The owner's VR video is seen in VR (its View Mode is VR).
    private var viewsVR: Bool {
        guard case .video(let window) = owner else { return false }
        return cinema.vrViewers.contains(window)
    }

    /// What the menu's icon shows for the cinema: the mode, else "Head" for head-locked sound.
    static func badge(owner: CinemaOwner) -> String? {
        let cinema = Cinema.shared
        let mode = cinema.mode(for: owner)
        // VR is the View Mode's badge already.
        if mode != .window, mode != .vr { return mode.title }
        return cinema.headLocked ? String(localized: "Head", comment: "Short badge: the sound is head-locked") : nil
    }

    var body: some View {
        // VR is a VR video's View Mode (`wantsVR`); while it is on, this
        // menu moves it between around you, the HUD and the Big Screen.
        ForEach(owner.modes.filter { $0 != .vr || viewsVR }) { mode in
            Button {
                close()
                Task { await cinema.setMode(mode, for: owner, open: openImmersiveSpace, dismiss: dismissImmersiveSpace) }
            } label: {
                PlayerChoiceRow(mode.title, isChecked: mode == cinema.mode(for: owner))
            }
            .disabled(mode.showsPicture && !bigScreenAvailable)
        }
        Divider()
        Text("Head-Locked Sound")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
        ForEach(RAVEHeadLockedSound.allCases, id: \.self) { sound in
            Button {
                close()
                Task {
                    await cinema.setHeadLockedMode(sound, for: owner,
                                                   open: openImmersiveSpace, dismiss: dismissImmersiveSpace)
                }
            } label: {
                PlayerChoiceRow(sound.title, isChecked: sound == cinema.headLockedMode)
            }
            .help(sound.help)
        }
        let mode = cinema.mode(for: owner)
        if mode == .hud || mode == .bigScreen {
            Divider()
            CinemaPassthroughControl(mode: mode)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        if mode == .hud {
            Divider()
            HUDStabilizationControl()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        if mode == .bigScreen {
            Divider()
            CinemaParallaxControl()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }
}

/// The passthrough filter for the HUD or the Big Screen, in the Cinema menu while that
/// mode is up: RAVE's filter buttons in a row that scrolls (the menu is 360 pt wide),
/// and the custom tint's sliders while Custom is picked.
struct CinemaPassthroughControl: View {
    let mode: CinemaMode
    @Bindable private var cinema = Cinema.shared

    var body: some View {
        let selected = cinema.passthroughFilter(for: mode)
        VStack(alignment: .leading, spacing: 6) {
            Text("Passthrough: \(selected.displayName)").font(.caption)
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(RAVEPassthroughFilter.allCases) { filter in
                        RAVEPassthroughFilterButton(
                            filter: filter, isSelected: filter == selected,
                            fill: filter == .custom ? cinema.passthroughTint.clamped.color : nil
                        ) {
                            cinema.setPassthroughFilter(filter, for: mode)
                        }
                        .frame(width: 66)
                        .accessibilityIdentifier("player.cinema.passthrough.\(filter.rawValue)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            if selected == .custom {
                RAVEPassthroughTintSliders(tint: $cinema.passthroughTint)
            }
        }
    }
}

/// The Big Screen's Motion Parallax switch, in the Cinema menu while the
/// screen is up. It acts on a video's AI 3D picture only: a real 3D video's
/// two eyes are fixed, and the film player's picture isn't drawn by the warp.
struct CinemaParallaxControl: View {
    @Bindable private var cinema = Cinema.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Motion Parallax", isOn: $cinema.motionParallax)
                .accessibilityIdentifier("player.cinema.motionParallax")
            Text("AI 3D videos: the background moves with your head, like a view through a window.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The HUD's Stabilization slider, in the Cinema menu while the HUD is up:
/// how much range of motion the picture keeps against the head. Less holds it
/// closer; the far left locks it to the head.
struct HUDStabilizationControl: View {
    @Bindable private var cinema = Cinema.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Stabilization: \(Int((cinema.hudStabilization * 100).rounded()))%").font(.caption)
            Slider(value: $cinema.hudStabilization, in: 0 ... 1, step: 0.05)
                .frame(minWidth: 120)
                .accessibilityIdentifier("player.cinema.hudStabilization")
            HStack {
                Text("Locked").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") { cinema.hudStabilization = 1 }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(cinema.hudStabilization == 1)
                Spacer()
                Text("Smooth").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// A video window's half of the cinema: Big Screen needs the AVFoundation
/// renderer, and the window's player goes to the screen.
struct CinemaVideoWindowHook: ViewModifier {
    let windowModel: VideoWindowModel
    let hudControls: AnyView
    let closePlayer: @MainActor () -> Void
    private var cinema: Cinema { .shared }
    private var owner: CinemaOwner { .video(ObjectIdentifier(windowModel)) }
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(SceneDelegate.self) private var sceneDelegate: SceneDelegate?

    private var onBigScreen: Bool { cinema.mode(for: owner).showsPicture }

    /// A VR video whose native player is up, in a window nothing else holds
    /// the cinema for.
    private var startsVRNow: Bool {
        windowModel.isVRVideo && windowModel.playbackRenderer == .nativeMetal
            && windowModel.nativePlayerGeneration > 0 && VROpening.automatically
            && (cinema.owner == nil || cinema.owner == owner || cinema.mode == .window)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: onBigScreen, initial: true) { _, on in
                windowModel.holdsBigScreen = on
                if on { prepare() }
            }
            .onChange(of: windowModel.playbackRenderer) {
                if onBigScreen { prepare() }
            }
            .onChange(of: windowModel.nativePlayerGeneration) { lendPlayer(); routeAudio() }
            .onChange(of: cinema.mode(for: owner), initial: true) { _, mode in
                if mode == .hud {
                    // The HUD starts with playback chrome tucked away; a tap
                    // on the picture still reveals it through screenTaps.
                    windowModel.isUIHidden = true
                }
                routeAudio()
            }
            // AI 3D and live 3D lend their plane to the screen.
            .onChange(of: windowModel.showsStereoPicture) { if onBigScreen { lendPlayer() }; routeAudio() }
            .onChange(of: windowModel.stereoEngine.map(ObjectIdentifier.init)) { if onBigScreen { lendPlayer() } }
            #if DEBUG
            // `-UITestDefault debugVideoCinemaMode=vr`: the first video window
            // goes into that mode once its player is up, for simulator runs.
            .task {
                guard let raw = HypnosDefaults.store.string(forKey: "debugVideoCinemaMode"),
                      let mode = CinemaMode(rawValue: raw), cinema.owner == nil else { return }
                for _ in 0 ..< 100 where windowModel.nativePlayer == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .seconds(1))
                await cinema.setMode(mode, for: owner, open: openImmersiveSpace, dismiss: dismissImmersiveSpace)
            }
            #endif
            .onChange(of: windowModel.vrFormat, initial: true) { _, format in
                cinema.setVRFormat(format, for: ObjectIdentifier(windowModel))
            }
            .onChange(of: cinema.mode(for: owner)) { _, mode in
                // Into VR from a stereo picture: the sphere takes the player.
                if mode == .vr || mode == .bigScreen || mode == .hud { lendPlayer() }
            }
            .onChange(of: cinema.screenTaps) {
                if cinema.owner == owner { windowModel.toggleUIVisibility() }
            }
            // A VR video's 3D is the sphere: View Mode's VR (or opening one,
            // below) asks for it, 2D or another video gives it back.
            .onChange(of: windowModel.wantsVR, initial: true) { _, wants in
                cinema.setViewsVR(wants, for: ObjectIdentifier(windowModel))
                let mode = cinema.mode(for: owner)
                // VR around the viewer, unless the HUD or the Big Screen
                // already show it as VR; 2D leaves only VR itself (the HUD
                // and the Big Screen go back to the flat picture).
                let target: CinemaMode? = wants ? (mode == .window ? .vr : nil) : (mode == .vr ? .window : nil)
                guard let target else { return }
                Task {
                    await cinema.setMode(target, for: owner, open: openImmersiveSpace, dismiss: dismissImmersiveSpace)
                }
            }
            .onChange(of: cinema.mode(for: owner)) { _, mode in
                // Back in the window (the space closed, or Window picked).
                if mode == .window, windowModel.wantsVR { windowModel.wantsVR = false }
                if mode == .window { windowModel.endFormatCompare() }
            }
            .onChange(of: windowModel.isVRVideo) { _, isVR in
                if !isVR, windowModel.wantsVR { windowModel.wantsVR = false }
            }
            .onChange(of: startsVRNow, initial: true) { _, start in
                // A VR video opens around the viewer once its player is up,
                // once per video: leaving VR keeps it left.
                guard start, !windowModel.startedVRAutomatically else { return }
                windowModel.startedVRAutomatically = true
                windowModel.wantsVR = true
                // The picture guessed the lens: offer the other readings.
                if windowModel.formatIsGuessed { windowModel.startFormatCompare() }
            }
            .onDisappear {
                cinema.setVRFormat(nil, for: ObjectIdentifier(windowModel))
                cinema.setViewsVR(false, for: ObjectIdentifier(windowModel))
                windowModel.holdsBigScreen = false
                let owner = owner
                Task { await Cinema.shared.release(owner, dismiss: dismissImmersiveSpace) }
            }
    }

    private func prepare() {
        cinema.hudVideoModel = windowModel
        cinema.hudControlsView = hudControls
        cinema.hudCloseAction = closePlayer
        // Live 3D and AI 3D come along (their plane moves to the screen).
        if windowModel.playbackRenderer == .webKit,
           !windowModel.switchToTranscodedStream(reason: "The Big Screen needs the AVFoundation renderer") {
            let owner = owner
            Task {
                await cinema.fail("This video can't play on the immersive screen: the server has no transcode this device can decode.",
                                  for: owner, dismiss: dismissImmersiveSpace)
            }
            windowModel.showQualityNotice(String(localized: "This video can't play on the immersive screen."))
            return
        }
        lendPlayer()
    }

    private func lendPlayer() {
        guard cinema.owner == owner else { return }
        // VR draws the decoded frames itself, so it takes the player, never a stereo plane.
        let stereo = windowModel.showsStereoPicture && cinema.mode != .vr ? windowModel.stereoEngine : nil
        cinema.setScreenStereo(stereo, for: owner)
        if stereo == nil {
            cinema.setScreenPlayer(windowModel.playbackRenderer == .nativeMetal ? windowModel.nativePlayer : nil, for: owner)
        }
        // A stereo picture draws its subtitles into itself when set to.
        let model = windowModel
        let drawnInPicture = stereo != nil
            && (HypnosDefaults.store.string(forKey: StereoSubtitleStyle.key)
                .flatMap(StereoSubtitleStyle.init(rawValue:)) ?? .inPicture) == .inPicture
        cinema.setSubtitles(drawnInPicture ? nil
                            : CinemaSubtitles(controller: model.subtitles, time: { [weak model] in model?.currentTime ?? 0 }),
                            for: owner)
    }

    private func routeAudio() {
        guard let player = windowModel.nativePlayer, let item = player.currentItem,
              let asset = item.asset as? AVURLAsset else { return }
        if cinema.mode(for: owner) == .hud || cinema.mode(for: owner) == .bigScreen {
            // A player the policy never saw (one made while the picture was
            // already in the HUD) has its layout probed first, without a scene,
            // so the HUD can tell stereo from surround.
            if player.spatialAudioIsMultichannel == nil {
                player.applySpatialAudioPolicy(for: asset)
            }
            // Let AVPlayer follow its VideoPlayerComponent in the immersive scene
            // instead of the window whose scene was named by the Metal renderer;
            // head-locked stereo plays unspatialized.
            cinema.applyHUDSound(to: player)
        } else {
            let identifier = sceneDelegate?.spatialAudioSceneIdentifier
            item.applySpatialAudioPolicy(sceneIdentifier: identifier)
            player.applySpatialAudioPolicy(for: asset, sceneIdentifier: identifier)
        }
    }
}

/// Sound and Picture's Cinema section.
struct CinemaSettings: View {
    @Bindable private var cinema = Cinema.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: String(localized: "Screen distance: %.0f m"), cinema.screenDistance)).font(.caption)
            Slider(value: $cinema.screenDistance, in: Cinema.screenDistanceRange, step: 1)
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: String(localized: "Screen height: %.0f° above eye level"), cinema.screenElevationDegrees)).font(.caption)
            Slider(value: $cinema.screenElevationDegrees, in: Cinema.screenElevationRange, step: 1)
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: String(localized: "Screen size: %.0f° (%.1f m wide)"), cinema.screenWidthDegrees, cinema.screenWidth))
                .font(.caption)
            Slider(value: $cinema.screenWidthDegrees, in: 30 ... 100, step: 1)
        }
        Picker("Big Screen Passthrough", selection: $cinema.bigScreenFilter) {
            ForEach(RAVEPassthroughFilter.allCases) { Text($0.displayName).tag($0) }
        }
        Picker("HUD Passthrough", selection: $cinema.hudFilter) {
            ForEach(RAVEPassthroughFilter.allCases) { Text($0.displayName).tag($0) }
        }
        if cinema.bigScreenFilter == .custom || cinema.hudFilter == .custom {
            RAVEPassthroughTintSliders(tint: $cinema.passthroughTint)
        }
        ForearmSleeveSettings()
        Text(verbatim: "Cinema: \(cinema.status)").font(.caption).foregroundStyle(.secondary)
    }
}
#endif
