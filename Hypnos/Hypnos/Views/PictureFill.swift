/*
 Hypnos

 Pinch to fill on iPhone and iPad, the way the system player does it: pinching
 out zooms a video until it covers the screen (a 16:9 film on a 4:3 iPad loses
 its left and right edges, a 2.39:1 one on a phone its bars), pinching in brings
 the whole picture back. Two states, no free zoom; the video window and the film
 player share it. Each player starts fitted.

 It covers the window, not the view's own frame: the players lay the picture
 out inside the safe area, so filling that frame left bars where the status bar
 and the home indicator are. The scale is worked out from where the fitted
 picture sits in the window, so a picture centred off the window's centre
 still reaches every edge.
*/

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum PictureFill {
    /// The scale that takes `picture` (a rect in window coordinates) to cover
    /// `window` while scaling about its own centre. 1 when either is empty.
    static func scale(picture: CGRect, window: CGRect) -> CGFloat {
        guard picture.width > 0, picture.height > 0, window.width > 0, window.height > 0 else { return 1 }
        let needX = max(picture.midX - window.minX, window.maxX - picture.midX) / (picture.width / 2)
        let needY = max(picture.midY - window.minY, window.maxY - picture.midY) / (picture.height / 2)
        return max(1, needX, needY)
    }

    /// Whether a player starts filled: a DEBUG launch flag
    /// (`-UITestDefault player.startsFilled=1`) so a run can check the fill
    /// without a pinch. Always false in a release build.
    static var startsFilled: Bool {
        #if DEBUG
        HypnosDefaults.store.bool(forKey: "player.startsFilled")
        #else
        false
        #endif
    }

    /// The rect a picture of `aspect` (width / height) takes fitted in `box`.
    static func fitted(aspect: CGFloat?, in box: CGRect) -> CGRect {
        guard let aspect, aspect > 0, box.width > 0, box.height > 0 else { return box }
        var size = CGSize(width: box.width, height: box.width / aspect)
        if size.height > box.height { size = CGSize(width: box.height * aspect, height: box.height) }
        return CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

extension View {
    /// Scales the picture to cover the window while `filled`. Put it on the
    /// picture only, so subtitles and controls stay as they are. `aspect`:
    /// the picture's shape when the view is larger than the picture (a
    /// player filling the screen and letterboxing inside); nil when the view
    /// is the picture.
    func pictureFill(_ filled: Bool, aspect: CGFloat?) -> some View {
        modifier(PictureFillModifier(filled: filled, aspect: aspect))
    }

    /// The pinch that switches `filled`: out to fill, in to fit. iOS only;
    /// visionOS and the Mac keep their own pinch zoom.
    func pictureFillGesture(_ filled: Binding<Bool>, enabled: Bool = true) -> some View {
        #if os(iOS)
        simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onEnded { value in
                    if value.magnification > 1.06 {
                        filled.wrappedValue = true
                    } else if value.magnification < 0.94 {
                        filled.wrappedValue = false
                    }
                },
            including: enabled ? .all : .subviews)
        #else
        self
        #endif
    }
}

private struct PictureFillModifier: ViewModifier {
    let filled: Bool
    let aspect: CGFloat?
    /// The view's frame in the window.
    @State private var box: CGRect = .zero

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { box = $0 }
            .scaleEffect(filled ? PictureFill.scale(picture: PictureFill.fitted(aspect: aspect, in: box),
                                                    window: Self.windowBounds) : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: filled)
        #else
        content
        #endif
    }

    #if os(iOS)
    /// The key window's bounds: `.global` coordinates are the window's.
    @MainActor private static var windowBounds: CGRect {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        return window.map { CGRect(origin: .zero, size: $0.bounds.size) } ?? .zero
    }
    #endif
}
