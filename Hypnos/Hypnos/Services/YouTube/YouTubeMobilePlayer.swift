/*
 Hypnos - YouTube's own mobile player as a stream source (sideload builds only: `HYPNOS_YOUTUBE`)

 The last resort before the backend, for what no API client plays: videos
 behind the account (age-restricted, private) and any day the player API's
 client values stop working. It loads the watch page of YouTube's mobile site
 in a hidden web view, **signed in as the app's YouTube account** when there
 is one, and lets YouTube's own scripts do what they do for a phone: sign the
 request, solve the `n` challenge, pick a format. Nothing here knows an API
 shape, a client name or a cipher, only that the page has a `<video>` and a
 player object that starts it, which is what keeps it working when the API
 clients drift.

 What makes the page hand over a URL (measured on macOS, 2026-11-21):
 - **MSE is hidden** (`MediaSource` and `ManagedMediaSource` are gone at
   document start). With them the page plays a `blob:` URL fed by SABR, which
   means nothing outside the page; without them it falls back to what an old
   iPhone got, a plain progressive MP4 (itag 18, H.264 + AAC, 360p at best) as
   the `<video>`'s `currentSrc`. googlevideo answers an AppleCoreMedia client
   for that URL with 206, so `AVPlayer` plays it as it is.
 - **`play()` is refused** and the player is told to start through its own API
   (`#movie_player.playVideo()`): an unstarted mobile player assigns no source
   until it is asked to play, and the refusal means nothing ever plays, so no
   playback ping, no view and no history entry. (Guests get a cookie prompt
   that stops the player booting by itself; asking it to start goes round it,
   and a signed-in session has no prompt.)
 - The reader is evaluated without a user gesture (the same WebKit SPI the
   feed page uses), so nothing the page does can count as a tap.

 The price is quality: one muxed 360p stream, stereo, no HDR, no surround, no
 renditions to pick. That is why it ranks after the device and iOS clients
 and after the backend when one is set up (its stream is up to 1080p), and
 why it is still better than an error. Known gap: a backend whose cookies
 have expired answers with a URL that then fails to play, which the resolver
 cannot see, so a backend user doesn't fall through to this source then
 (`YouTubeResolver`).

 The page is attached to a window of the app, clipped to nothing, because
 WebKit only runs a page that sits in a visible window (see
 `YouTubePageHost`). tvOS has no public WebKit, so it has no such source.
 */

#if HYPNOS_YOUTUBE && canImport(WebKit)

import DebugTrace
import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What the mobile page's player gave.
enum YouTubeMobileOutcome {
    case playable(YouTubeResolution)
    /// YouTube's own reason the video can't be watched here ("Private
    /// video", "Sign in to confirm your age"), as the page showed it.
    case refused(String)
    /// The page never produced an answer (no window, no network, a changed
    /// page): nothing is known about the video.
    case unavailable
}

@MainActor
enum YouTubeMobilePlayer {
    /// A first look at a watch page, the player booting and the format the
    /// page picks take a few seconds each; past this the page isn't going to
    /// answer.
    private static let timeout: Duration = .seconds(25)

    /// DEBUG: skip the API clients and take this source first, to try it on a
    /// video they play (`-UITestDefault youtube.forcePageStream=1`).
    static var isForced: Bool {
        #if DEBUG
        HypnosDefaults.store.bool(forKey: "youtube.forcePageStream")
        #else
        false
        #endif
    }

    static func resolve(_ id: YouTubeVideoID) async -> YouTubeMobileOutcome {
        do {
            try YouTubeConsent.require()
        } catch {
            return .unavailable
        }
        let run = Run(id: id)
        defer { run.tearDown() }
        do {
            let answer = try await run.read()
            switch answer {
            case .stream(let url, let title, let duration):
                AppLogger.youtube.info("Mobile page played \(id.rawValue, privacy: .private(mask: .hash)): \(url.host ?? "-", privacy: .public)")
                let video = GalleryVideo(
                    identity: id.videoIdentity,
                    thumbnailURL: YouTubeInnertube.thumbnailURL(for: id),
                    streamURL: url,
                    title: title,
                    duration: duration,
                    fileName: title
                )
                return .playable(YouTubeResolution(video: video, source: .page))
            case .refused(let reason):
                AppLogger.youtube.info("Mobile page refused the video: \(reason, privacy: .private)")
                return .refused(reason)
            }
        } catch {
            AppLogger.youtube.error("Mobile page gave nothing: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            return .unavailable
        }
    }

    // MARK: - One page load

    private enum Answer {
        case stream(URL, title: String?, duration: TimeInterval?)
        case refused(String)
    }

    private enum PageError: LocalizedError {
        case noWindow
        case loadFailed(String)
        case timedOut(String)
        case mediaSourceStillPresent

        var errorDescription: String? {
            switch self {
            case .noWindow: "no window to host the page"
            case .loadFailed(let why): "the page didn't load: \(why)"
            case .timedOut(let state): "the page never offered a stream (\(state))"
            case .mediaSourceStillPresent: "the page still plays through MSE"
            }
        }
    }

    @MainActor
    private final class Run: NSObject, WKNavigationDelegate {
        let id: YouTubeVideoID
        private var webView: WKWebView?
        private var host: Hosted?
        private var loadError: String?

        init(id: YouTubeVideoID) {
            self.id = id
        }

        func read() async throws -> Answer {
            let configuration = WKWebViewConfiguration()
            let controller = WKUserContentController()
            controller.addUserScript(WKUserScript(
                source: YouTubeMobilePlayer.documentStart,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true,
                in: .page
            ))
            configuration.userContentController = controller
            configuration.websiteDataStore = YouTubeAccount.dataStore
            configuration.mediaTypesRequiringUserActionForPlayback = .all
            #if !os(macOS)
            configuration.allowsInlineMediaPlayback = true
            #endif
            let view = WKWebView(frame: CGRect(origin: .zero, size: YouTubePageHost.pageSize), configuration: configuration)
            view.customUserAgent = YouTubeAccount.userAgent
            view.navigationDelegate = self
            webView = view
            guard let hosted = Hosted(view) else { throw PageError.noWindow }
            host = hosted

            var components = URLComponents(string: "https://m.youtube.com/watch")!
            components.queryItems = [URLQueryItem(name: "v", value: id.rawValue)]
            view.load(URLRequest(url: components.url!))

            let deadline = ContinuousClock.now + YouTubeMobilePlayer.timeout
            var lastState = "loading"
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if let loadError { throw PageError.loadFailed(loadError) }
                if let state = await poll(view) {
                    lastState = state.name
                    switch state.name {
                    case "ready":
                        guard let src = state.src, let url = URL(string: src) else { break }
                        // A broadcast has its own, better source.
                        if state.isLive { return .refused("This is a live stream.") }
                        return .stream(url, title: state.title, duration: state.duration)
                    case "unplayable":
                        return .refused(state.reason ?? "YouTube won't play this video here.")
                    case "mse":
                        throw PageError.mediaSourceStillPresent
                    default:
                        break
                    }
                }
                try await Task.sleep(for: .milliseconds(400))
            }
            throw PageError.timedOut(lastState)
        }

        func tearDown() {
            webView?.navigationDelegate = nil
            webView?.stopLoading()
            host?.remove()
            webView = nil
            host = nil
        }

        // MARK: Reading the page

        private struct PageState: Decodable {
            var name: String
            var src: String?
            var title: String?
            var duration: TimeInterval?
            var reason: String?
            var isLive: Bool

            enum CodingKeys: String, CodingKey { case name = "s", src, title, duration, reason, isLive = "live" }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                src = try c.decodeIfPresent(String.self, forKey: .src)
                title = try c.decodeIfPresent(String.self, forKey: .title)
                duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
                reason = try c.decodeIfPresent(String.self, forKey: .reason)
                isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
            }
        }

        private func poll(_ view: WKWebView) async -> PageState? {
            guard let json = await evaluateWithoutUserGesture(YouTubeMobilePlayer.pollScript, in: view),
                  let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(PageState.self, from: data)
        }

        /// `evaluateJavaScript` counts as a tap and lets a page start media;
        /// WebKit's SPI for running a script without one doesn't. Falls back
        /// to the public call if a future WebKit drops it: the page's `play()`
        /// is refused either way.
        private func evaluateWithoutUserGesture(_ script: String, in view: WKWebView) async -> String? {
            typealias Evaluate = @convention(c) (AnyObject, Selector, NSString, @escaping @convention(block) (Any?, Error?) -> Void) -> Void
            let selector = NSSelectorFromString("_evaluateJavaScriptWithoutUserGesture:completionHandler:")
            return await withCheckedContinuation { continuation in
                guard view.responds(to: selector) else {
                    view.evaluateJavaScript(script) { result, _ in continuation.resume(returning: result as? String) }
                    return
                }
                let evaluate = unsafeBitCast(view.method(for: selector), to: Evaluate.self)
                evaluate(view, selector, script as NSString) { result, _ in continuation.resume(returning: result as? String) }
            }
        }

        // MARK: Navigation

        func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
            loadError = (error as NSError).localizedDescription
        }
    }

    // MARK: - The page's side

    /// At document start, in the page's own world: no MSE, and nothing plays.
    private static let documentStart = """
    (function () {
      ['MediaSource', 'ManagedMediaSource', 'WebKitMediaSource'].forEach(function (name) {
        try { delete window[name]; } catch (e) {}
        try { window[name] = undefined; } catch (e) {}
      });
      HTMLMediaElement.prototype.play = function () {
        return Promise.reject(new DOMException('Playback is blocked', 'NotAllowedError'));
      };
    })();
    """

    /// One look at the page: what it says about the video, starting the player
    /// once it exists (a second time every dozen looks, if it has no source).
    /// Answers `{s: waiting | ready | unplayable | mse, …}` as JSON.
    private static let pollScript = """
    (function () {
      function text(r) {
        if (!r) return '';
        if (r.simpleText) return r.simpleText;
        return (r.runs || []).map(function (x) { return x.text; }).join('');
      }
      var h = window.__hypnosPage = window.__hypnosPage || { looks: 0 };
      h.looks++;
      var response = window.ytInitialPlayerResponse;
      var status = response && response.playabilityStatus;
      if (status && status.status && status.status !== 'OK') {
        var screen = status.errorScreen && status.errorScreen.playerErrorMessageRenderer;
        var reason = status.reason || text(screen && screen.reason) || text(screen && screen.subreason);
        return JSON.stringify({ s: 'unplayable', reason: reason });
      }
      var failure = document.querySelector('.ytp-error-content-wrap-reason');
      if (failure && failure.textContent.trim()) {
        return JSON.stringify({ s: 'unplayable', reason: failure.textContent.trim() });
      }
      var player = document.getElementById('movie_player');
      var video = document.querySelector('video');
      var src = (video && video.currentSrc) || '';
      if (!src && player && typeof player.playVideo === 'function' && (h.looks === 1 || h.looks % 12 === 0)) {
        try { player.playVideo(); } catch (e) {}
      }
      if (/^(blob|mediasource):/.test(src)) return JSON.stringify({ s: 'mse' });
      if (/^https?:/.test(src) && video.readyState >= 1) {
        var details = (response && response.videoDetails) || {};
        var live = !!details.isLive || video.duration === Infinity;
        return JSON.stringify({
          s: 'ready', src: src, title: details.title || '',
          duration: isFinite(video.duration) && video.duration > 0 ? video.duration : null,
          live: live
        });
      }
      return JSON.stringify({ s: 'waiting' });
    })()
    """

    // MARK: - A window to run in

    /// The page's place in a window: full phone size inside a zero-size
    /// container that clips it, as `YouTubePageHost` does for the feed's page.
    @MainActor
    private final class Hosted {
        #if canImport(UIKit)
        private let container = UIView()

        init?(_ page: UIView) {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
            guard let window = windows.first(where: \.isKeyWindow) ?? windows.first(where: { !$0.isHidden }) else { return nil }
            container.clipsToBounds = true
            container.isUserInteractionEnabled = false
            container.accessibilityElementsHidden = true
            container.frame = .zero
            page.frame = CGRect(origin: .zero, size: YouTubePageHost.pageSize)
            container.addSubview(page)
            window.addSubview(container)
        }

        func remove() {
            container.removeFromSuperview()
        }
        #else
        private let container = NSView()
        private var ownWindow: NSWindow?

        init?(_ page: NSView) {
            container.wantsLayer = true
            container.layer?.masksToBounds = true
            container.frame = .zero
            page.frame = CGRect(origin: .zero, size: YouTubePageHost.pageSize)
            container.addSubview(page)
            if let content = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView {
                content.addSubview(container)
                return
            }
            // No window of the app is up (a headless run): a borderless one of
            // the page's size, behind everything and see-through.
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: YouTubePageHost.pageSize),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = true
            window.alphaValue = 0.01
            window.hasShadow = false
            container.frame = CGRect(origin: .zero, size: YouTubePageHost.pageSize)
            window.contentView = container
            window.orderBack(nil)
            ownWindow = window
        }

        func remove() {
            container.removeFromSuperview()
            ownWindow?.close()
            ownWindow = nil
        }
        #endif
    }
}

#endif
