/*
 Hypnos - tvOS fullscreen photo viewer

 Siri Remote replaces the visionOS/iOS viewer's swipe and ornament: left/
 right (`.onMoveCommand`) move to the previous/next image, and Play/Pause
 (`.onPlayPauseCommand`) starts the app's slideshow (`onSlideshow`: the
 presenter closes the viewer and starts it over what the viewer was opened
 from, see `TVSlideshowView`). Select shows the picture's info and rating
 (`TVMediaInfoPanel`); Menu closes that first.
 There is no adjustments popover, no 3D mode, no share sheet — none of
 `PhotoDisplayView`'s machinery is reused, deliberately (see
 `Hypnos/CLAUDE.md` "tvOS"): this is a plain full-resolution image behind
 the Menu button, which `fullScreenCover` wires up for free.

 `.onMoveCommand` can't tell a swipe on the touch surface from a press on
 the clickpad's edge (or an arrow on any other remote), and the two read in
 opposite directions: a swipe drags the photo (left brings the next one in,
 as in Photos), a press points at where to go (right is next).
 `TVArrowPressObserver` sees presses first, so the move command knows which
 it was.

 A step slides at once: the neighbours are decoded ahead (`TVDecodedPhotos`),
 and a picture not ready yet slides in as its thumbnail and sharpens in place.
 Up zooms (2×, 4×); while zoomed the touch surface pans (`TVTouchPan`), the
 clickpad's edges pan or zoom, and Menu fits the picture before it closes.

 An animated GIF, APNG, WebP or HEIF sequence plays (`TVAnimatedImageView`,
 ImageIO's own frame timing) where the other platforms use WebKit, which
 tvOS lacks; its first frame is decoded like any picture and shows meanwhile.
 */

#if os(tvOS)

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

struct TVPhotoViewerView: View {
    let images: [GalleryImage]
    let startIndex: Int
    /// Requests the next page from the caller's source when navigation gets
    /// near the end of what's loaded so far — same trigger the grid uses.
    var onLoadMore: () async -> Void = {}
    /// Play/Pause: the presenter's slideshow of what this viewer walks.
    var onSlideshow: (() -> Void)?

    @State private var index: Int
    @State private var currentImage: UIImage?
    /// The picture's encoded bytes while it is an animation; nil for a still.
    @State private var animatedData: Data?
    /// Index `currentImage` belongs to; keys the image's identity so a change
    /// animates as a transition instead of swapping in place.
    @State private var shownIndex: Int
    /// Edge the next photo slides in from. Set when the user steps, before the
    /// photo loads, so the outgoing one already leaves the matching way.
    @State private var slideEdge: Edge = .trailing
    @State private var isLoading = false
    /// The info and rating panel over the picture (Select).
    @State private var showsInfo = false
    /// Decoded pictures around the one on screen, so a step slides at once.
    @State private var decoded = TVDecodedPhotos()
    /// Zoom (up/down on the remote) and where the zoomed picture is panned to.
    @State private var zoom = ZoomPanState()
    @State private var screenSize: CGSize = .zero
    /// The zoom hint shows for a moment after each zoom change.
    @State private var zoomHintVisible = false
    @State private var zoomHintTask: Task<Void, Never>?

    /// A Stash picture's panel has its rating buttons to focus; any other
    /// picture's panel is only read, and the viewer keeps the remote.
    private var panelTakesFocus: Bool { showsInfo && image?.stashId != nil }
    @FocusState private var hasFocus: Bool
    @State private var arrowPresses = TVArrowPressObserver()
    @State private var touchPan = TVTouchPan()
    @Environment(\.dismiss) private var dismiss

    init(images: [GalleryImage], startIndex: Int, onLoadMore: @escaping () async -> Void = {},
         onSlideshow: (() -> Void)? = nil) {
        self.images = images
        self.startIndex = startIndex
        self.onLoadMore = onLoadMore
        self.onSlideshow = onSlideshow
        _index = State(initialValue: startIndex)
        _shownIndex = State(initialValue: startIndex)
    }

    private static let maxDisplayPixels: CGFloat = 3840
    /// The zoom steps up and down walk through.
    private static let zoomSteps: [CGFloat] = [1, 2, 4]

    private var image: GalleryImage? { images[safe: index] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let currentImage {
                Group {
                    if let animatedData {
                        TVAnimatedImageView(data: animatedData, poster: currentImage)
                    } else {
                        Image(platformImage: currentImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    }
                }
                // tvOS insets the safe area for TV overscan; without this the
                // picture is letterboxed on all four sides. The frame first,
                // so the fit is made against the whole screen.
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .ignoresSafeArea()
                .id(shownIndex)
                .transition(.asymmetric(
                    insertion: .move(edge: slideEdge).combined(with: .opacity),
                    removal: .move(edge: slideEdge == .trailing ? .leading : .trailing)
                        .combined(with: .opacity)))
            }
            if isLoading {
                ProgressView()
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { screenSize = $0 }
        .overlay(alignment: .top) {
            if zoomHintVisible {
                Text(zoomHint)
                    .font(.callout)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 50)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: zoomHintVisible)
        // Remote events (swipes, clickpad edges, Play/Pause) only reach a
        // focused view, and a bare ZStack never takes focus. While the info
        // panel shows, focus is its rating buttons'.
        .background(TVArrowPressObserver.Host(observer: arrowPresses, extra: touchPan.recognizer))
        .focusable(!panelTakesFocus)
        .focused($hasFocus)
        .onAppear {
            hasFocus = true
            touchPan.onPan = { delta in pan(by: delta) }
        }
        .onTapGesture { showsInfo = true }
        .onMoveCommand { direction in
            guard !panelTakesFocus else { return }
            let pressed = arrowPresses.justPressed()
            if zoom.isZoomed {
                // Swipes pan through the touch surface (`TVTouchPan`); the
                // clickpad's edges move the picture a step, or zoom.
                guard pressed else { return }
                let step = screenSize.width / 4
                switch direction {
                case .up: changeZoom(by: 1)
                case .down: changeZoom(by: -1)
                case .left: pan(by: CGSize(width: step, height: 0), animated: true)
                case .right: pan(by: CGSize(width: -step, height: 0), animated: true)
                default: break
                }
                return
            }
            // A press points where to go; a swipe drags the photo, so a left
            // swipe brings the next one in, as in the Photos app.
            let forward: Int = pressed ? 1 : -1
            switch direction {
            case .right: step(by: forward)
            case .left: step(by: -forward)
            case .up: changeZoom(by: 1)
            default: break
            }
        }
        .onPlayPauseCommand {
            onSlideshow?()
        }
        .onExitCommand(perform: exit)
        // Over the picture, not inside it: arrows pressed in the panel must
        // reach the focus engine, and the move command above would take them.
        .overlay(alignment: .bottom) {
            if showsInfo, let image {
                TVMediaInfoPanel(image: image)
                    .padding(.horizontal, 80)
                    .padding(.bottom, 60)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onExitCommand(perform: exit)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showsInfo)
        .onChange(of: zoom.isZoomed) { _, zoomed in touchPan.recognizer.isEnabled = zoomed }
        .task(id: index) {
            await load()
        }
        .onDisappear { zoomHintTask?.cancel() }
    }

    private var zoomHint: String {
        let scale = Int(zoom.scale.rounded())
        return zoom.isZoomed
            ? String(localized: "\(scale)× · Swipe to Move · Down to Zoom Out · Menu to Fit",
                     comment: "Apple TV photo viewer hint while zoomed in")
            : String(localized: "Fit", comment: "Apple TV photo viewer hint after zooming back out")
    }

    /// Menu: the info panel first, then the zoom, then the viewer.
    private func exit() {
        if showsInfo {
            showsInfo = false
            hasFocus = true
        } else if zoom.isZoomed {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { zoom.reset() }
            showZoomHint()
        } else {
            dismiss()
        }
    }

    private func changeZoom(by steps: Int) {
        let steps0 = Self.zoomSteps
        let current = steps0.lastIndex { $0 <= zoom.scale + 0.01 } ?? 0
        let target = steps0[min(max(current + steps, 0), steps0.count - 1)]
        guard target != zoom.scale else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            // Zoom about the screen's centre: what is in the middle stays there.
            var next = zoom
            next.offset = CGSize(width: zoom.offset.width * target / zoom.scale,
                                 height: zoom.offset.height * target / zoom.scale)
            next.scale = target
            zoom = clamped(next)
        }
        showZoomHint()
    }

    private func pan(by delta: CGSize, animated: Bool = false) {
        guard zoom.isZoomed else { return }
        var next = zoom
        next.offset.width += delta.width
        next.offset.height += delta.height
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { zoom = clamped(next) }
        } else {
            zoom = clamped(next)
        }
    }

    /// Keeps the zoomed picture over the screen: it pans as far as its own
    /// edges, not into the bars around a picture of another shape.
    private func clamped(_ state: ZoomPanState) -> ZoomPanState {
        var fitted = screenSize
        if let size = currentImage?.size, size.width > 0, size.height > 0,
           screenSize.width > 0, screenSize.height > 0 {
            let fit = min(screenSize.width / size.width, screenSize.height / size.height)
            fitted = CGSize(width: size.width * fit, height: size.height * fit)
        }
        let limitX = max(0, (fitted.width * state.scale - screenSize.width) / 2)
        let limitY = max(0, (fitted.height * state.scale - screenSize.height) / 2)
        var result = state
        result.offset = CGSize(width: min(max(state.offset.width, -limitX), limitX),
                               height: min(max(state.offset.height, -limitY), limitY))
        return result
    }

    private func showZoomHint() {
        zoomHintVisible = true
        zoomHintTask?.cancel()
        zoomHintTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            zoomHintVisible = false
        }
    }

    private func step(by delta: Int) {
        let next = index + delta
        guard next >= 0, next < images.count else { return }
        slideEdge = delta > 0 ? .trailing : .leading
        index = next
        zoom.reset()
        // The slide starts now, with the decoded picture when it was read
        // ahead and the grid's thumbnail otherwise; the full picture takes
        // its place when it arrives. Waiting for it made a swipe animate
        // seconds after the remote was touched.
        let ready = decoded[next]
        let placeholder = ready == nil ? decoded.thumbnail(next) : nil
        withAnimation(.easeInOut(duration: 0.35)) {
            currentImage = ready?.still ?? placeholder
            animatedData = ready?.animated
            shownIndex = next
        }
        if index >= images.count - 3 {
            Task { await onLoadMore() }
        }
    }

    private func load() async {
        let target = index
        if let ready = decoded[target] {
            show(ready, at: target)
        } else {
            // The thumbnail first, if one is cached, while the picture loads.
            if currentImage == nil, let image = images[safe: target],
               let thumbnail = await ImageLoader.shared.cachedRemoteThumbnail(from: image.thumbnailURL) {
                if !Task.isCancelled, index == target, currentImage == nil { currentImage = thumbnail }
            }
            isLoading = true
            let photo = await Self.decode(images[safe: target])
            guard !Task.isCancelled else { return }
            isLoading = false
            if let photo {
                decoded[target] = photo
                show(photo, at: target)
            } else if currentImage == nil || shownIndex != target {
                show(TVDecodedPhoto(still: nil, animated: nil), at: target)
            }
        }
        // Read the neighbours ahead, the way the user is going first, so the
        // next step slides straight to a sharp picture. Cancelled with the
        // task when the user steps on; what was decoded stays.
        decoded.keep(around: target, count: images.count)
        let ahead = slideEdge == .trailing ? [target + 1, target - 1] : [target - 1, target + 1]
        for neighbour in ahead + [slideEdge == .trailing ? target + 2 : target - 2]
        where images.indices.contains(neighbour) {
            if decoded.thumbnail(neighbour) == nil, let image = images[safe: neighbour],
               let thumbnail = await ImageLoader.shared.cachedRemoteThumbnail(from: image.thumbnailURL) {
                decoded.setThumbnail(thumbnail, at: neighbour)
            }
            guard !Task.isCancelled else { return }
            guard abs(neighbour - target) == 1, decoded[neighbour] == nil else { continue }
            let photo = await Self.decode(images[safe: neighbour])
            guard !Task.isCancelled else { return }
            if let photo { decoded[neighbour] = photo }
        }
    }

    private func show(_ photo: TVDecodedPhoto, at target: Int) {
        guard index == target else { return }
        if shownIndex == target {
            // Already slid in as a thumbnail: sharpen in place.
            currentImage = photo.still ?? currentImage
            animatedData = photo.animated
        } else {
            withAnimation(.easeInOut(duration: 0.35)) {
                currentImage = photo.still
                animatedData = photo.animated
                shownIndex = target
            }
        }
    }

    /// Downloads (or reads from the disk cache) and decodes one picture, off
    /// the main actor. 4K is the most a TV can show, so nothing above that is
    /// ever decoded.
    private static func decode(_ image: GalleryImage?) async -> TVDecodedPhoto? {
        guard let image,
              let data = try? await ImageLoader.shared.loadRawData(from: image.fullSizeURL),
              !Task.isCancelled else { return nil }
        let maxPixels = maxDisplayPixels
        return await Task.detached(priority: .userInitiated) {
            // Decoded now, not when first drawn, so the slide has nothing left to do.
            let still = MetalImageRenderer.downsampledImage(from: data, maxDimension: maxPixels)?
                .preparingForDisplay()
            return TVDecodedPhoto(still: still, animated: TVAnimatedImage.isAnimated(data) ? data : nil)
        }.value
    }
}

/// A picture ready to show: its decoded still, and its bytes while animated.
struct TVDecodedPhoto: @unchecked Sendable {
    let still: UIImage?
    let animated: Data?
}

/// The viewer's read-ahead: decoded pictures and thumbnails for the one on
/// screen and its neighbours. At 4K a decoded picture is ~33 MB, so only the
/// two either side are kept.
struct TVDecodedPhotos {
    private var photos: [Int: TVDecodedPhoto] = [:]
    private var thumbnails: [Int: UIImage] = [:]

    subscript(index: Int) -> TVDecodedPhoto? {
        get { photos[index] }
        set { photos[index] = newValue }
    }

    func thumbnail(_ index: Int) -> UIImage? { thumbnails[index] }
    mutating func setThumbnail(_ image: UIImage, at index: Int) { thumbnails[index] = image }

    mutating func keep(around index: Int, count: Int) {
        photos = photos.filter { abs($0.key - index) <= 1 }
        thumbnails = thumbnails.filter { abs($0.key - index) <= 3 }
    }
}

/// Swipes on the Siri Remote's touch surface as a continuous pan, for moving
/// a zoomed picture. Off until the picture is zoomed: until then a swipe is a
/// move command, which steps to the next picture.
@MainActor
final class TVTouchPan: NSObject {
    let recognizer = UIPanGestureRecognizer()
    var onPan: ((CGSize) -> Void)?
    private var last: CGPoint = .zero

    override init() {
        super.init()
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        recognizer.cancelsTouchesInView = false
        recognizer.isEnabled = false
        recognizer.addTarget(self, action: #selector(handle(_:)))
    }

    @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
        let translation = recognizer.translation(in: recognizer.view)
        switch recognizer.state {
        case .began:
            last = translation
        case .changed:
            // The picture follows the finger, as on a touch screen.
            onPan?(CGSize(width: (translation.x - last.x) * 1.5, height: (translation.y - last.y) * 1.5))
            last = translation
        default:
            last = .zero
        }
    }
}

/// Notes the remote's arrow presses (clickpad edges, D-pads,
/// keyboards) without ever handling one: it fails on sight and cancels
/// nothing, so the press still reaches the focused view as a move command.
/// Gesture recognizers get each press before the view does, and swipes on
/// the touch surface aren't presses, so a move command arriving just after
/// one of these was a press.
final class TVArrowPressObserver: UIGestureRecognizer {
    private var lastPress: TimeInterval = -.infinity

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = []
        allowedPressTypes = [UIPress.PressType.leftArrow, .rightArrow, .upArrow, .downArrow].map { NSNumber(value: $0.rawValue) }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        if presses.contains(where: { [.leftArrow, .rightArrow, .upArrow, .downArrow].contains($0.type) }) {
            lastPress = ProcessInfo.processInfo.systemUptime
        }
        state = .failed
    }

    /// Whether the move command being handled came from a press.
    func justPressed() -> Bool {
        ProcessInfo.processInfo.systemUptime - lastPress < 0.5
    }

    /// Attaches the observer to the window while the viewer is on screen:
    /// presses travel up from the focused view, and the window is above it.
    struct Host: UIViewRepresentable {
        let observer: TVArrowPressObserver
        /// Another recognizer to attach beside it (the photo viewer's pan).
        var extra: UIGestureRecognizer?

        func makeUIView(context: Context) -> HostView { HostView(observer: observer, extra: extra) }
        func updateUIView(_ view: HostView, context: Context) {}
        static func dismantleUIView(_ view: HostView, coordinator: ()) { view.detach() }
    }

    final class HostView: UIView {
        let observer: TVArrowPressObserver
        let extra: UIGestureRecognizer?

        init(observer: TVArrowPressObserver, extra: UIGestureRecognizer?) {
            self.observer = observer
            self.extra = extra
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(observer)
            if let extra { window?.addGestureRecognizer(extra) }
        }

        func detach() {
            observer.view?.removeGestureRecognizer(observer)
            if let extra { extra.view?.removeGestureRecognizer(extra) }
        }
    }
}

#endif
