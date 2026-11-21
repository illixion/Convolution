/*
 Hypnos - YouTube through the account's own page (sideload builds only: `HYPNOS_YOUTUBE`)

 The last resort before an error, for what the signed-out API clients don't
 play: videos behind the account (age-restricted, private) and any day their
 client values stop working. It opens YouTube's mobile site in a hidden page
 **signed in as the app's YouTube account** and asks from inside it, so the
 account's cookies never leave the web engine; only the answer does.

 1. **The TV client, signed in, at full quality.** From the page, a script
    asks the player API as the TV client (the Samsung values the surround
    track uses), signed with the account's `SAPISIDHASH` as YouTube's own
    pages sign their requests. Measured 2026-11-21 against a signed-in
    account: an age-restricted video (`Tq92D6wQ1mg`) answered OK, and a 4K60
    HDR one (`LXb3EKWsInQ`) listed every format up to 2160p60 HDR (AV1 701,
    VP9.2 337). The formats are plain or `signatureCipher` URLs whose `n`
    and signature challenges `YouTubePlayerScript` answers; then googlevideo
    serves any byte range to a client with no cookies and no PO token (206
    deep into both files with an AppleCoreMedia user agent; the web clients'
    URLs stop with 403 after the first megabyte without one). The formats
    become an HLS master on loopback (`YouTubeAdaptiveStreams`) with AAC
    audio: AV1 up to 4K60 HDR where the chip decodes it, else VP9 (WebM,
    through the Matroska remux) above H.264's 1080p60 or for HDR.
    A pre-roll holds the URLs back for its length (`preRollSeconds`).
 2. **The page's own player, 360p** (WebKit only). If the account isn't
    signed in or the TV client refuses, the watch page's player is asked for
    its source with MSE hidden: it then falls back to a progressive MP4
    (itag 18, H.264 + AAC, 360p) as the `<video>`'s `currentSrc`, solved and
    signed by YouTube's own scripts, which keeps working when the API
    clients drift. `play()` is refused at document start and the player is
    started through `#movie_player.playVideo()` (an unstarted mobile player
    assigns no source until asked), so nothing ever plays: no view, no
    history entry. (Guests get a cookie prompt; asking the player goes round
    it.) Reads run without a user gesture (WebKit SPI).

 YouTube's own reason ("Private video", "Sign in to confirm your age") is
 handed back when both refuse.

 The page sits in a window of the app, clipped to nothing, because a page
 only runs in a visible window (see `YouTubePageHost`). visionOS, iOS and
 macOS use a WKWebView on `YouTubeAccount.dataStore`. tvOS uses the private
 `UIWebView` the YouTube tab uses (its cookies are the account), on the home
 page rather than a watch page, since HTML5 video crashes it; so tvOS has the
 TV-client step and not the 360p one.

 Gaps: the video's 5.1 track isn't in the master (the surround splice asks
 signed out, so an age-restricted video stays stereo). Not yet tried: a
 private video, a signed-in session with pre-roll ads, tvOS, the app itself
 signed in (checked with answers saved from a signed-in page).
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
#if canImport(WebKit)
import WebKit
#endif
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What the account's page gave.
enum YouTubeMobileOutcome {
    case playable(YouTubeResolution)
    /// YouTube's own reason the video can't be watched here ("Private
    /// video", "Sign in to confirm your age").
    case refused(String)
    /// The page never produced an answer (no window, no network, a changed
    /// page): nothing is known about the video.
    case unavailable
}

@MainActor
enum YouTubeMobilePlayer {
    /// A watch page, the TV client's answer and the page's player each take a
    /// few seconds; past this the page isn't going to answer.
    private static let timeout: Duration = .seconds(30)
    /// The longest pre-roll worth waiting out before the 360p page source.
    private static let longestPreRoll: TimeInterval = 45

    /// DEBUG: skip the API clients and take this source first, to try it on a
    /// video they play (`-UITestDefault youtube.forcePageStream=1`).
    static var isForced: Bool {
        #if DEBUG
        HypnosDefaults.store.bool(forKey: "youtube.forcePageStream")
        #else
        false
        #endif
    }

    /// DEBUG: skip the TV client and take the page's own 360p player
    /// (`-UITestDefault youtube.pagePlayerOnly=1`).
    private static var pagePlayerOnly: Bool {
        #if DEBUG
        HypnosDefaults.store.bool(forKey: "youtube.pagePlayerOnly")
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
        // The player script's signature timestamp goes into the TV client's
        // request, and the same script answers its challenges.
        let script = Task { try? await YouTubePlayerScript.shared.player() }
        #if DEBUG
        // A TV-client answer saved from a signed-in page, put through the rest
        // of the path (`-UITestDefault youtube.pageAnswerFile=<path>`).
        if let path = HypnosDefaults.store.string(forKey: "youtube.pageAnswerFile"),
           let data = FileManager.default.contents(atPath: path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let player = await script.value {
            return await compose(id, json: json, player: player)
        }
        #endif
        let page = Page(id: id)
        defer { page.tearDown() }
        do {
            guard page.open() else { throw PageError.noWindow }
            let deadline = ContinuousClock.now + timeout
            var refusal: String?

            if !pagePlayerOnly, let player = await script.value {
                switch try await askTVClient(page, player: player, deadline: deadline) {
                case .answer(let json):
                    switch await compose(id, json: json, player: player) {
                    case .playable(let resolution): return .playable(resolution)
                    case .refused(let reason): refusal = reason
                    case .unavailable: break
                    }
                case .guest:
                    AppLogger.youtube.info("Account page: not signed in, so no TV client")
                case .failed(let why):
                    AppLogger.youtube.error("Account page: the TV client failed: \(why, privacy: .public)")
                }
            }

            guard page.hasPlayer else { return refusal.map(YouTubeMobileOutcome.refused) ?? .unavailable }
            switch try await readPagePlayer(page, deadline: deadline) {
            case .stream(let url, let title, let duration):
                AppLogger.youtube.info("Mobile page played \(id.rawValue, privacy: .private(mask: .hash)) at 360p: \(url.host ?? "-", privacy: .public)")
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
                return .refused(refusal ?? reason)
            }
        } catch {
            AppLogger.youtube.error("Account page gave nothing: \(error.localizedDescription) (\(error.logCode, privacy: .public))")
            return .unavailable
        }
    }

    // MARK: - The TV client, from the page

    private enum TVAnswer {
        case answer([String: Any])
        case guest
        case failed(String)
    }

    private struct TVState: Decodable {
        var s: String
        var body: String?
        var why: String?
    }

    private static func askTVClient(_ page: Page, player: YouTubePlayerScript.Player, deadline: ContinuousClock.Instant) async throws -> TVAnswer {
        let script = tvScript(id: page.id, signatureTimestamp: player.signatureTimestamp)
        var last = "loading"
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let error = page.loadError { throw PageError.loadFailed(error) }
            if let text = await page.evaluate(script), let data = text.data(using: .utf8),
               let state = try? JSONDecoder().decode(TVState.self, from: data) {
                last = state.s
                switch state.s {
                case "done":
                    guard let body = state.body?.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                        return .failed("unreadable answer")
                    }
                    return .answer(json)
                case "guest": return .guest
                case "failed": return .failed(state.why ?? "?")
                default: break
                }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        return .failed("no answer (\(last))")
    }

    /// The TV client's answer as something to play: an HLS master of its
    /// formats with their challenges answered, or YouTube's reason.
    private static func compose(_ id: YouTubeVideoID, json: [String: Any], player: YouTubePlayerScript.Player) async -> YouTubeMobileOutcome {
        let answeredAt = Date()
        let info = YouTubeInnertube.playerInfo(id, json)
        guard info.status == "OK" else {
            AppLogger.youtube.info("Account's TV client: \(info.status, privacy: .public)")
            return info.reason.map(YouTubeMobileOutcome.refused) ?? .unavailable
        }
        if info.isLive, let hls = info.hlsURL {
            AppLogger.youtube.info("Account's TV client: a live stream's manifest")
            return .playable(YouTubeResolution(video: YouTubeResolver.makeVideo(id: id, info: info, streamURL: hls),
                                               source: .page, isLive: true))
        }
        let raw = ((json["streamingData"] as? [String: Any])?["adaptiveFormats"] as? [[String: Any]]) ?? []
        do {
            let formats = try await answered(raw, player: player).compactMap(YouTubeAdaptiveFormat.init)
            let wait = answeredAt.addingTimeInterval(YouTubeInnertube.preRollSeconds(json)).timeIntervalSinceNow
            guard wait < longestPreRoll else {
                AppLogger.youtube.info("Account's TV client: a \(Int(wait), privacy: .public) s pre-roll; not waiting")
                return .unavailable
            }
            // A second's margin: googlevideo's clock and ours differ a little.
            if wait > -1 {
                AppLogger.youtube.info("Account's TV client: waiting out a \(wait, format: .fixed(precision: 1), privacy: .public) s pre-roll")
                try await Task.sleep(for: .seconds(wait + 1))
            }
            guard let master = await YouTubeAdaptiveStreams.resolve(YouTubeAdaptiveInfo(info: info, formats: formats)) else {
                return .unavailable
            }
            AppLogger.youtube.info("Account's TV client: \(raw.count, privacy: .public) formats composed")
            return .playable(YouTubeResolution(video: YouTubeResolver.makeVideo(id: id, info: info, streamURL: master),
                                               source: .page))
        } catch {
            AppLogger.youtube.error("Account's TV client formats: \(error.localizedDescription, privacy: .public) (\(error.logCode, privacy: .public))")
            return .unavailable
        }
    }

    /// Each format with a plain `url` whose `n` (and signature, for a
    /// `signatureCipher`) is answered; everything else in the URL stays as
    /// YouTube sent it. One solver run answers them all.
    private static func answered(_ formats: [[String: Any]], player: YouTubePlayerScript.Player) async throws -> [[String: Any]] {
        struct Pending {
            var json: [String: Any]
            var components: URLComponents
            var n: String?
            var signature: (value: String, parameter: String)?
        }
        var pending: [Pending] = []
        for json in formats {
            var base = json["url"] as? String
            var signature: (value: String, parameter: String)?
            if base == nil, let cipher = json["signatureCipher"] as? String {
                let fields = URLComponents(string: "?" + cipher)?.queryItems ?? []
                base = fields.first { $0.name == "url" }?.value
                if let s = fields.first(where: { $0.name == "s" })?.value {
                    signature = (s, fields.first { $0.name == "sp" }?.value ?? "signature")
                }
            }
            guard let base, let components = URLComponents(string: base) else { continue }
            let n = components.percentEncodedQueryItems?.first { $0.name == "n" }?.value?.removingPercentEncoding
            pending.append(Pending(json: json, components: components, n: n, signature: signature))
        }
        let answers = try await YouTubePlayerScript.shared.solve(
            n: Array(Set(pending.compactMap(\.n))),
            signatures: Array(Set(pending.compactMap(\.signature?.value))),
            for: player
        )
        func encoded(_ value: String) -> String {
            value.addingPercentEncoding(
                withAllowedCharacters: CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?"))
            ) ?? value
        }
        return pending.compactMap { item in
            var components = item.components
            var items = components.percentEncodedQueryItems ?? []
            if let n = item.n {
                guard let solved = answers.n[n] else { return nil }
                items = items.map { $0.name == "n" ? URLQueryItem(name: "n", value: encoded(solved)) : $0 }
            }
            if let signature = item.signature {
                guard let solved = answers.signatures[signature.value] else { return nil }
                items.append(URLQueryItem(name: signature.parameter, value: encoded(solved)))
            }
            components.percentEncodedQueryItems = items
            guard let url = components.url else { return nil }
            var json = item.json
            json["url"] = url.absoluteString
            json["signatureCipher"] = nil
            return json
        }
    }

    /// Asks once, then reports: `{s: noconfig | guest | pending | done | failed}`,
    /// with the answer's `body` (only what playing needs) once done. The
    /// request is the page's own kind: same origin, the account's cookies,
    /// `SAPISIDHASH` over the `SAPISID` cookie (SHA-1 written out, since
    /// tvOS's `UIWebView` may have no `crypto.subtle`), and the page's
    /// session index, delegated session (a brand account) and visitor id.
    private static func tvScript(id: YouTubeVideoID, signatureTimestamp: Int) -> String {
        """
        (function (videoId, sts, clientVersion) {
          var h = window.__hypnosTV = window.__hypnosTV || { s: 'idle' };
          if (h.s !== 'idle') return JSON.stringify({ s: h.s, body: h.body, why: h.why });
          var cfg = window.ytcfg && typeof window.ytcfg.get === 'function' ? window.ytcfg : null;
          var context = cfg && cfg.get('INNERTUBE_CONTEXT');
          if (!context) return JSON.stringify({ s: 'noconfig' });
          var sapisid = '';
          document.cookie.split(/;\\s*/).forEach(function (c) {
            if (c.indexOf('SAPISID=') === 0) sapisid = c.slice(8);
          });
          if (!sapisid) { h.s = 'guest'; return JSON.stringify({ s: 'guest' }); }

          function sha1(text) {
            function rotl(n, s) { return (n << s) | (n >>> (32 - s)); }
            var bytes = unescape(encodeURIComponent(text)), length = bytes.length, words = [];
            for (var i = 0; i < length; i++) words[i >> 2] |= bytes.charCodeAt(i) << (24 - (i % 4) * 8);
            words[length >> 2] |= 0x80 << (24 - (length % 4) * 8);
            words[(((length + 8) >> 6) + 1) * 16 - 1] = length * 8;
            var H = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0], W = [];
            for (var b = 0; b < words.length; b += 16) {
              var a = H[0], bb = H[1], c = H[2], d = H[3], e = H[4];
              for (var t = 0; t < 80; t++) {
                W[t] = t < 16 ? (words[b + t] | 0) : rotl(W[t - 3] ^ W[t - 8] ^ W[t - 14] ^ W[t - 16], 1);
                var f = t < 20 ? ((bb & c) | (~bb & d)) + 0x5A827999
                  : t < 40 ? (bb ^ c ^ d) + 0x6ED9EBA1
                  : t < 60 ? ((bb & c) | (bb & d) | (c & d)) + 0x8F1BBCDC
                  : (bb ^ c ^ d) + 0xCA62C1D6;
                var next = (rotl(a, 5) + f + e + W[t]) | 0;
                e = d; d = c; c = rotl(bb, 30); bb = a; a = next;
              }
              H[0] = (H[0] + a) | 0; H[1] = (H[1] + bb) | 0; H[2] = (H[2] + c) | 0;
              H[3] = (H[3] + d) | 0; H[4] = (H[4] + e) | 0;
            }
            return H.map(function (x) { return ('00000000' + (x >>> 0).toString(16)).slice(-8); }).join('');
          }

          var visitor = cfg.get('VISITOR_DATA') || ((context.client || {}).visitorData) || '';
          var now = Math.floor(Date.now() / 1000);
          var xhr = new XMLHttpRequest();
          xhr.open('POST', '/youtubei/v1/player?prettyPrint=false');
          xhr.setRequestHeader('Content-Type', 'application/json');
          xhr.setRequestHeader('Authorization', 'SAPISIDHASH ' + now + '_' + sha1(now + ' ' + sapisid + ' ' + location.origin));
          xhr.setRequestHeader('X-Origin', location.origin);
          xhr.setRequestHeader('X-Goog-AuthUser', String(cfg.get('SESSION_INDEX') || 0));
          if (cfg.get('DELEGATED_SESSION_ID')) xhr.setRequestHeader('X-Goog-PageId', String(cfg.get('DELEGATED_SESSION_ID')));
          if (visitor) xhr.setRequestHeader('X-Goog-Visitor-Id', visitor);
          xhr.onload = function () {
            if (xhr.status !== 200) { h.why = 'HTTP ' + xhr.status; h.s = 'failed'; return; }
            try {
              var j = JSON.parse(xhr.responseText);
              // The TV client leaves out the title, author and description;
              // a watch page has them for the same video.
              var details = j.videoDetails || {};
              var page = (window.ytInitialPlayerResponse || {}).videoDetails || {};
              if (page.videoId === videoId) {
                ['title', 'author', 'shortDescription', 'keywords', 'viewCount'].forEach(function (key) {
                  if (details[key] === undefined && page[key] !== undefined) details[key] = page[key];
                });
              }
              h.body = JSON.stringify({
                playabilityStatus: j.playabilityStatus, videoDetails: details,
                streamingData: j.streamingData, adPlacements: j.adPlacements, adSlots: j.adSlots
              });
              h.s = 'done';
            } catch (e) { h.why = 'unreadable'; h.s = 'failed'; }
          };
          xhr.onerror = function () { h.why = 'network'; h.s = 'failed'; };
          xhr.send(JSON.stringify({
            context: { client: {
              clientName: 'TVHTML5', clientVersion: clientVersion, deviceMake: 'Samsung',
              deviceModel: 'SmartTV', clientScreen: 'WATCH', hl: 'en', gl: 'US', visitorData: visitor
            } },
            videoId: videoId, contentCheckOk: true, racyCheckOk: true,
            playbackContext: { contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS', signatureTimestamp: sts } }
          }));
          h.s = 'pending';
          return JSON.stringify({ s: 'pending' });
        })('\(id.rawValue)', \(signatureTimestamp), '\(YouTubeInnertube.tvClientVersion)')
        """
    }

    // MARK: - The page's own player (360p)

    private enum PlayerAnswer {
        case stream(URL, title: String?, duration: TimeInterval?)
        case refused(String)
    }

    private struct PlayerState: Decodable {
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

    private static func readPagePlayer(_ page: Page, deadline: ContinuousClock.Instant) async throws -> PlayerAnswer {
        var last = "loading"
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let error = page.loadError { throw PageError.loadFailed(error) }
            if let text = await page.evaluate(pollScript), let data = text.data(using: .utf8),
               let state = try? JSONDecoder().decode(PlayerState.self, from: data) {
                last = state.name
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
        throw PageError.timedOut(last)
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

    // MARK: - The page

    #if canImport(WebKit)

    /// A watch page in a WKWebView on the account's data store.
    @MainActor
    private final class Page: NSObject, WKNavigationDelegate {
        let id: YouTubeVideoID
        private(set) var loadError: String?
        private var webView: WKWebView?
        private var host: Hosted?
        /// The watch page's player can give the 360p source.
        let hasPlayer = true

        init(id: YouTubeVideoID) {
            self.id = id
        }

        func open() -> Bool {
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
            guard let hosted = Hosted(view) else { return false }
            host = hosted
            var components = URLComponents(string: "https://m.youtube.com/watch")!
            components.queryItems = [URLQueryItem(name: "v", value: id.rawValue)]
            view.load(URLRequest(url: components.url!))
            return true
        }

        /// `evaluateJavaScript` counts as a tap and lets a page start media;
        /// WebKit's SPI for running a script without one doesn't. Falls back
        /// to the public call if a future WebKit drops it: the page's `play()`
        /// is refused either way.
        func evaluate(_ script: String) async -> String? {
            guard let view = webView else { return nil }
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

        func tearDown() {
            webView?.navigationDelegate = nil
            webView?.stopLoading()
            host?.remove()
            webView = nil
            host = nil
        }

        func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
            loadError = (error as NSError).localizedDescription
        }
    }

    #elseif os(tvOS)

    /// The home page in the private `UIWebView` (`YouTubePageSession`), whose
    /// cookies are the account. Not a watch page: HTML5 video crashes it.
    @MainActor
    private final class Page {
        let id: YouTubeVideoID
        let loadError: String? = nil
        let hasPlayer = false
        private var webView: UIView?
        private var host: Hosted?

        init(id: YouTubeVideoID) {
            self.id = id
        }

        func open() -> Bool {
            let view = YouTubePageSession.makeLegacyWebView(frame: CGRect(origin: .zero, size: YouTubePageHost.pageSize))
            view.isUserInteractionEnabled = false
            webView = view
            guard let hosted = Hosted(view) else { return false }
            host = hosted
            (view as AnyObject).loadRequest?(URLRequest(url: YouTubeAccount.homeURL))
            return true
        }

        /// Every call counts as a tap here; the document-start script (run
        /// again first, as `YouTubePageSession` does) refuses `play()`.
        func evaluate(_ script: String) async -> String? {
            guard let view = webView else { return nil }
            return (view as AnyObject).stringByEvaluatingJavaScript?(
                from: YouTubePageScript.legacyDocumentStart + ";" + script
            ) ?? nil
        }

        func tearDown() {
            if let view = webView { (view as AnyObject).loadRequest?(URLRequest(url: URL(string: "about:blank")!)) }
            host?.remove()
            webView = nil
            host = nil
        }
    }

    #endif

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
