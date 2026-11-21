/*
 Hypnos - YouTube's own page player as a stream (sideload builds only: `HYPNOS_YOUTUBE`)

 What m.youtube.com plays, at the quality it plays it, taken from the page
 itself: a watch page, signed in as the app's YouTube account, plays the
 video muted in a hidden WKWebView, and every buffer its player appends to
 its MediaSource is handed to the app as it is appended. Those are plain
 WebM streams (an init segment, then whole Clusters, one track each), so
 whatever the page does to fetch them (its own protocol, its PO tokens, the
 account's cookies) stays inside the page; the app only ever sees media.
 Nothing about YouTube's API or URLs is reproduced here, which is the point:
 this keeps working as long as the mobile site plays the video.

 Measured 2026-11-21 (macOS 27.2, the iPhone user agent, signed out): the
 page picked 2160p and appended 3840x2160 VP9 at 59.94 fps with Opus, up to
 11 MB/s through the message handler; the bytes made a valid WebM whose
 3,378 frames AVFoundation decoded.

 - **What the page may pick.** The capture script, at document start, tells
   the page's player that MP4 (H.264, AV1, AAC) doesn't play, so it streams
   VP9 and Opus in WebM, which `MatroskaLiveTrack` reads (and every chip
   here decodes VP9, with the supplemental decoder the app registers). The
   player's quality is held at the best it lists. HDR: the page is told the
   display is HDR when the app's player can present it.
 - **The page's bytes to the player.** Each append goes to Swift as base64
   (a `FileReader` data URL: WebKit doesn't pass typed arrays through a
   message handler), numbered so they are taken in the order appended.
   `MatroskaLiveTrack` keeps the frames on disk and cuts them into the
   slots of a VOD HLS (video and audio playlists of 10 s slots over the
   video's length), served from `LoopbackHTTPServer`. A VOD playlist gives
   the player a duration and lets it seek anywhere.
 - **The page follows the player.** A slot the page hasn't delivered waits
   in its request (up to `slotWait`): if the page is heading there it plays
   on, otherwise it is seeked to the slot (each seek starts a new run in
   the track, so nothing is spliced). Far enough ahead of the slots asked
   for (`leadPause`), the page pauses, and plays again under `leadResume`.
   A minute with no request ends the stream (`idleLimit`).
 - **Ads and other videos.** Appends while the player shows an ad, or plays
   a video other than this one (autoplay at the end), are not passed on.

 The page plays muted and is never shown, but it does play: the video is
 decoded twice (the page and the app's player), and YouTube sees a view
 from the account, as watching in Safari would.
 Not on tvOS: its `UIWebView` has no message handler to hand bytes over.
 */

#if HYPNOS_YOUTUBE && canImport(WebKit)

import AVFoundation
import DebugTrace
import Foundation
import MatroskaRemux
import Synchronization
import WebKit

@MainActor
final class YouTubePageStream: NSObject {
    enum Outcome {
        case playable(YouTubeResolution)
        case refused(String)
        case unavailable
    }

    /// Opening: the page, its player and the first clusters; and at most
    /// this long including ads, which are waited out (or skipped where the
    /// page offers Skip).
    private static let openTimeout: Duration = .seconds(35)
    private static let openTimeoutWithAds: Duration = .seconds(150)
    /// How long a request for a slot the page hasn't delivered waits.
    nonisolated static let slotWait: Duration = .seconds(40)
    /// Seconds the page runs ahead of the slots asked for: it buffers only
    /// about 10 s past its own playhead, and a slot is cut once the keyframe
    /// after it has arrived, so at the player's own speed it would be just
    /// in time. Under `leadHurry` it plays at `hurryRate`; over `leadEasy`
    /// at 1x; over `leadPause` it pauses, until it is under `leadResume`.
    private static let leadHurry: Double = 20
    private static let leadEasy: Double = 45
    private static let hurryRate: Double = 2
    private static let leadPause: Double = 110
    private static let leadResume: Double = 60
    /// A stream nobody has asked anything of for this long is ended.
    private static let idleLimit: TimeInterval = 75

    private static var streams: [String: YouTubePageStream] = [:]

    /// Plays `id` through the account's page; `startAt` is where the page
    /// starts (the playlist covers the whole video either way).
    static func open(_ id: YouTubeVideoID, startAt: Double = 0) async -> Outcome {
        for stream in streams.values where stream.id == id { stream.tearDown(reason: "the video opened again") }
        let stream = YouTubePageStream(id: id)
        guard stream.load(startAt: startAt) else { return .unavailable }
        let outcome = await stream.waitUntilPlayable()
        if case .playable = outcome {
            streams[stream.prefix] = stream
            stream.startPacing()
        } else {
            stream.tearDown(reason: "it never became playable")
        }
        return outcome
    }

    let id: YouTubeVideoID
    let prefix = "ytpage-" + UUID().uuidString.prefix(8).lowercased()
    private var webView: WKWebView?
    private var host: YouTubeMobilePlayer.Hosted?
    private var loadError: String?
    private let video: MatroskaLiveTrack
    private let audio: MatroskaLiveTrack
    private let videoFeed: Feed
    private let audioFeed: Feed
    private var served: Served?
    private var pacing: Task<Void, Never>?
    /// Buffer ids the page made, by kind.
    private var bufferKinds: [Int: MatroskaTrack.Kind] = [:]
    /// Messages arrive out of order (each append's base64 is made by its
    /// own FileReader); they are taken in the order they were posted.
    private var pendingMessages: [Int: [String: Any]] = [:]
    private var nextMessage = 1
    private var stalledSince: ContinuousClock.Instant?
    /// The page is paused because it is far enough ahead.
    private var heldForLead = false
    private var lastSeek: (time: Double, at: ContinuousClock.Instant)?
    private var rate: Double = 1
    private var lastState: PageState?

    private init(id: YouTubeVideoID) {
        self.id = id
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("YouTubePageStream", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tag = prefix
        video = try! MatroskaLiveTrack(kind: .video, slotSeconds: 10, storage: folder.appendingPathComponent("\(tag)-video"))
        audio = try! MatroskaLiveTrack(kind: .audio, slotSeconds: 10, storage: folder.appendingPathComponent("\(tag)-audio"))
        videoFeed = Feed(track: video, name: "video")
        audioFeed = Feed(track: audio, name: "audio")
        super.init()
    }

    // MARK: - The page

    private func load(startAt: Double) -> Bool {
        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(
            source: Self.captureScript(id: id, hdr: AVPlayer.eligibleForHDRPlayback),
            injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page
        ))
        controller.add(MessageRelay(self), contentWorld: .page, name: "hypnosStream")
        configuration.userContentController = controller
        configuration.websiteDataStore = YouTubeAccount.dataStore
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if !os(macOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.allowsAirPlayForMediaPlayback = false
        let view = WKWebView(frame: CGRect(origin: .zero, size: YouTubePageHost.pageSize), configuration: configuration)
        view.customUserAgent = YouTubeAccount.userAgent
        view.navigationDelegate = self
        webView = view
        guard let hosted = YouTubeMobilePlayer.Hosted(view) else { return false }
        host = hosted
        var components = URLComponents(string: "https://m.youtube.com/watch")!
        var items = [URLQueryItem(name: "v", value: id.rawValue)]
        if startAt >= 1 { items.append(URLQueryItem(name: "t", value: "\(Int(startAt))s")) }
        components.queryItems = items
        view.load(URLRequest(url: components.url!))
        AppLogger.youtube.info("Page stream \(self.prefix, privacy: .public): opening the watch page")
        return true
    }

    private func evaluate(_ script: String) async -> String? {
        guard let webView else { return nil }
        return try? await webView.evaluateJavaScript(script) as? String
    }

    private func tearDown(reason: String) {
        pacing?.cancel()
        pacing = nil
        if Self.streams[prefix] === self { Self.streams[prefix] = nil }
        LoopbackHTTPServer.shared.unregister(prefix: prefix)
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView?.loadHTMLString("", baseURL: nil)
        host?.remove()
        webView = nil
        host = nil
        videoFeed.finish()
        audioFeed.finish()
        AppLogger.youtube.info("Page stream \(self.prefix, privacy: .public) ended: \(reason, privacy: .public)")
    }

    // MARK: - Messages from the page

    fileprivate func receive(_ body: [String: Any]) {
        guard let seq = body["seq"] as? Int else { return }
        pendingMessages[seq] = body
        drainMessages()
    }

    private func drainMessages() {
        while let message = pendingMessages.removeValue(forKey: nextMessage) {
            nextMessage += 1
            stalledSince = nil
            take(message)
        }
        // One that never comes (a FileReader that failed) holds the rest back
        // for a second at most.
        guard !pendingMessages.isEmpty else { return }
        let now = ContinuousClock.now
        if let since = stalledSince, now - since > .seconds(1), let next = pendingMessages.keys.min() {
            AppLogger.youtube.error("Page stream: message \(self.nextMessage, privacy: .public) never came; going on from \(next, privacy: .public)")
            nextMessage = next
            stalledSince = nil
            drainMessages()
        } else if stalledSince == nil {
            stalledSince = now
        }
    }

    private func take(_ message: [String: Any]) {
        switch message["k"] as? String {
        case "add":
            guard let buffer = message["id"] as? Int, let type = message["type"] as? String else { return }
            bufferKinds[buffer] = type.hasPrefix("video") ? .video : .audio
            AppLogger.youtube.info("Page stream: the page streams \(type, privacy: .public)")
        case "data":
            guard let buffer = message["id"] as? Int, let base64 = message["b64"] as? String,
                  let kind = bufferKinds[buffer] else { return }
            (kind == .video ? videoFeed : audioFeed).send(.data(base64))
        case "jump":
            videoFeed.send(.jump)
            audioFeed.send(.jump)
        default:
            break
        }
    }

    // MARK: - Opening

    private struct PageState: Decodable {
        var s: String
        var reason: String?
        var title: String?
        var author: String?
        var duration: Double?
        var live: Bool?
        var t: Double?
        var paused: Bool?
        var ended: Bool?
        var ad: Bool?
        var skipped: Bool?
        var q: String?
        var rate: Double?
    }

    private func readState() async -> PageState? {
        guard let text = await evaluate(Self.stateScript), let data = text.data(using: .utf8) else { return nil }
        let state = try? JSONDecoder().decode(PageState.self, from: data)
        lastState = state
        return state
    }

    private func waitUntilPlayable() async -> Outcome {
        let started = ContinuousClock.now
        var deadline = started + Self.openTimeout
        var last = "loading"
        var adSeconds = 0.0
        var looks = 0
        var reloaded = false
        while ContinuousClock.now < deadline {
            if let loadError {
                AppLogger.youtube.error("Page stream: the page didn't load: \(loadError, privacy: .public)")
                return .unavailable
            }
            if !reloaded, bufferKinds.isEmpty, ContinuousClock.now - started > .seconds(12), lastState?.ad != true {
                // The page sometimes sits on a black screen for a while
                // before its player starts (seen in Safari with ads blocked);
                // a reload starts it.
                reloaded = true
                AppLogger.youtube.info("Page stream: no media after 12 s; reloading the page")
                webView?.reload()
                deadline = max(deadline, ContinuousClock.now + Self.openTimeout)
            }
            if let state = await readState() {
                last = state.s + (state.ad == true ? " (ad)" : "")
                looks += 1
                if looks % 5 == 0 {
                    AppLogger.youtube.info("Page stream opening: \(state.s, privacy: .public) at \(state.t ?? -1, format: .fixed(precision: 1), privacy: .public) s of \(state.duration ?? -1, format: .fixed(precision: 1), privacy: .public)\(state.paused == true ? " paused" : "", privacy: .public)\(state.ad == true ? " ad" : "", privacy: .public)\(state.skipped == true ? " skipped" : "", privacy: .public) q \(state.q ?? "-", privacy: .public)")
                }
                if state.ad == true {
                    // An ad plays first: its time doesn't count.
                    adSeconds += 0.4
                    deadline = min(started + Self.openTimeoutWithAds, started + Self.openTimeout + .seconds(adSeconds))
                }
                if state.s == "unplayable" {
                    AppLogger.youtube.info("Page stream: the page won't play it: \(state.reason ?? "-", privacy: .private)")
                    return state.reason.map(Outcome.refused) ?? .unavailable
                }
                if state.live == true {
                    AppLogger.youtube.info("Page stream: a live stream, which this doesn't carry")
                    return .unavailable
                }
                if let duration = state.duration, duration > 0,
                   let videoFormat = await video.format, let audioFormat = await audio.format,
                   await video.initSegment != nil, await audio.initSegment != nil,
                   let master = await publish(duration: duration, video: videoFormat, audio: audioFormat) {
                    AppLogger.youtube.info("Page stream \(self.prefix, privacy: .public): \(videoFormat.codecName, privacy: .public) \(videoFormat.width, privacy: .public)x\(videoFormat.height, privacy: .public) \(videoFormat.videoRange, privacy: .public) at \(videoFormat.framesPerSecond ?? 0, format: .fixed(precision: 2), privacy: .public) fps, \(audioFormat.codecName, privacy: .public) \(audioFormat.channels, privacy: .public) ch, \(duration, format: .fixed(precision: 0), privacy: .public) s; quality \(state.q ?? "-", privacy: .public)")
                    let video = GalleryVideo(identity: id.videoIdentity, thumbnailURL: YouTubeInnertube.thumbnailURL(for: id),
                                             streamURL: master, title: state.title, duration: duration,
                                             fileName: state.title)
                    return .playable(YouTubeResolution(video: video, source: .page))
                }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        AppLogger.youtube.error("Page stream: nothing to play after \((ContinuousClock.now - started).formatted(.units(allowed: [.seconds], width: .narrow)), privacy: .public) (\(last, privacy: .public), \(Int(adSeconds), privacy: .public) s of ads)")
        return .unavailable
    }

    /// Registers the slots and publishes the master; returns its URL.
    private func publish(duration: Double, video videoFormat: LiveTrackFormat, audio audioFormat: LiveTrackFormat) async -> URL? {
        let served = Served(video: video, audio: audio, duration: duration) { [weak self] time in
            Task { @MainActor in self?.want(time) }
        }
        guard let base = await LoopbackHTTPServer.shared.register(prefix: prefix, handler: { path in await served.respond(path) })
        else { return nil }
        self.served = served
        var lines = [
            "#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Original\",DEFAULT=YES,AUTOSELECT=YES,CHANNELS=\"\(audioFormat.channels)\",URI=\"\(base.appendingPathComponent("audio.m3u8").absoluteString)\"",
        ]
        var stream = "#EXT-X-STREAM-INF:BANDWIDTH=\(Self.bandwidth(videoFormat)),CODECS=\"\(videoFormat.codecs),\(audioFormat.codecs)\""
        stream += ",RESOLUTION=\(videoFormat.width)x\(videoFormat.height)"
        if let rate = videoFormat.framesPerSecond { stream += String(format: ",FRAME-RATE=%.3f", rate) }
        stream += ",VIDEO-RANGE=\(videoFormat.videoRange),AUDIO=\"audio\""
        lines += [stream, base.appendingPathComponent("video.m3u8").absoluteString]
        return await LoopbackPlaylistServer.shared.publish(lines.joined(separator: "\n") + "\n")
    }

    /// What the master says a variant needs: a guess from its size (the
    /// player only reads it to choose among variants, and there is one).
    private static func bandwidth(_ format: LiveTrackFormat) -> Int {
        let pixels = Double(format.width * format.height) * ((format.framesPerSecond ?? 30) > 31 ? 1.5 : 1)
        let base = Int(pixels * 2.5)
        return format.videoRange == "SDR" ? base : base * 13 / 10
    }

    // MARK: - Following the player

    /// A slot from `time` was asked for and isn't there.
    private func want(_ time: Double) {
        Task {
            let run = await video.currentRun
            let now = ContinuousClock.now
            // Heading there: let it play on.
            if let run, time >= run.lowerBound - 1, time <= run.upperBound + 45 {
                if heldForLead { await hold(false, reason: "a slot ahead was asked for") }
                return
            }
            if let lastSeek, abs(lastSeek.time - time) < 15, now - lastSeek.at < .seconds(12) { return }
            lastSeek = (time, now)
            AppLogger.youtube.info("Page stream: seeking the page to \(time, format: .fixed(precision: 1), privacy: .public) s for the player")
            heldForLead = false
            _ = await evaluate("window.__hypnosStreamControl && window.__hypnosStreamControl.seek(\(max(0, time - 0.5)))")
        }
    }

    private func hold(_ held: Bool, reason: String) async {
        heldForLead = held
        AppLogger.youtube.info("Page stream: \(held ? "pausing" : "playing", privacy: .public) the page (\(reason, privacy: .public))")
        _ = await evaluate("window.__hypnosStreamControl && window.__hypnosStreamControl.hold(\(held))")
    }

    private func startPacing() {
        pacing = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let served = self.served else { return }
                if served.idleSeconds > Self.idleLimit {
                    self.tearDown(reason: "nothing asked for \(Int(Self.idleLimit)) s")
                    return
                }
                let state = await self.readState()
                tick += 1
                if tick % 5 == 0 {
                    let videoSpans = await self.video.covered.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" }
                    let audioSpans = await self.audio.covered.map { "\(Int($0.lowerBound))-\(Int($0.upperBound))" }
                    let megabytes = (await self.video.bytesIn + self.audio.bytesIn) >> 20
                    AppLogger.youtube.info("Page stream: page at \(state?.t ?? -1, format: .fixed(precision: 1), privacy: .public) s ×\(state?.rate ?? 0, format: .fixed(precision: 1), privacy: .public)\(state?.paused == true ? " paused" : "", privacy: .public)\(state?.ad == true ? " (ad)" : "", privacy: .public), asked to \(served.askedUpTo, format: .fixed(precision: 0), privacy: .public) s; video \(videoSpans.joined(separator: ","), privacy: .public), audio \(audioSpans.joined(separator: ","), privacy: .public); \(megabytes, privacy: .public) MB")
                }
                guard let run = await self.video.currentRun else { continue }
                let lead = run.upperBound - served.askedUpTo
                if !self.heldForLead, lead > Self.leadPause {
                    await self.hold(true, reason: "\(Int(lead)) s ahead of the player")
                } else if self.heldForLead, lead < Self.leadResume {
                    await self.hold(false, reason: "\(Int(lead)) s ahead of the player")
                }
                let rate = lead < Self.leadHurry ? Self.hurryRate : lead > Self.leadEasy ? 1 : self.rate
                if rate != self.rate {
                    self.rate = rate
                    AppLogger.youtube.info("Page stream: the page plays at \(rate, format: .fixed(precision: 1), privacy: .public)x (\(Int(lead), privacy: .public) s ahead)")
                    _ = await self.evaluate("window.__hypnosStreamControl && window.__hypnosStreamControl.rate(\(rate))")
                }
            }
        }
    }

    // MARK: - Scripts

    /// At document start, in the page's world: the capture, the codec
    /// steering, and the controls the app calls.
    private static func captureScript(id: YouTubeVideoID, hdr: Bool) -> String {
        """
        (function (videoId, hdr) {
          var seq = 0, nextBuffer = 1;
          function send(m) { try { window.webkit.messageHandlers.hypnosStream.postMessage(m); } catch (e) {} }
          function post(m) { m.seq = ++seq; send(m); }
          function player() { return document.getElementById('movie_player'); }
          // The video's own length (the player's, which stays the video's
          // during an ad): media of another length (an ad's) isn't the
          // video. The player's ad-showing class stays on after some ads,
          // so it only counts when the length isn't known.
          function length() {
            var p = player();
            try { var n = p && p.getDuration && p.getDuration(); if (n > 0) return n; } catch (e) {}
            var r = window.ytInitialPlayerResponse, d = r && r.videoDetails;
            return d && d.videoId === videoId ? Number(d.lengthSeconds) || 0 : 0;
          }
          function isAdMedia(duration) {
            var n = length();
            if (n > 0 && isFinite(duration) && duration > 0) return Math.abs(duration - n) > 2.5;
            var p = player();
            return !!(p && p.classList && p.classList.contains('ad-showing'));
          }
          function isAd(sb) { return isAdMedia(sb && sb.__hypnosSource ? sb.__hypnosSource.duration : NaN); }
          window.__hypnosIsAdMedia = isAdMedia;
          function isOther() {
            var p = player();
            try { var d = p && p.getVideoData && p.getVideoData(); return !!(d && d.video_id && d.video_id !== videoId); } catch (e) { return false; }
          }
          // No ads: the ad placements come out of every player response the
          // page reads, as content blockers' YouTube rules do.
          function prune(o) {
            if (o && typeof o === 'object') {
              delete o.adPlacements; delete o.playerAds; delete o.adSlots; delete o.adBreakHeartbeatParams;
              if (o.playerResponse) prune(o.playerResponse);
            }
            return o;
          }
          var initial;
          try {
            Object.defineProperty(window, 'ytInitialPlayerResponse', {
              configurable: true, get: function () { return initial; }, set: function (v) { initial = prune(v); }
            });
          } catch (e) {}
          var parse = JSON.parse;
          JSON.parse = function () {
            var r = parse.apply(this, arguments);
            if (r && typeof r === 'object' && (r.adPlacements || r.playerAds || r.adSlots || r.playerResponse)) prune(r);
            return r;
          };
          if (window.Response) {
            var json = Response.prototype.json;
            Response.prototype.json = function () {
              return json.call(this).then(function (r) {
                if (r && typeof r === 'object') { prune(r); if (Array.isArray(r)) r.forEach(prune); }
                return r;
              });
            };
          }
          // MP4 (H.264, AV1, AAC) doesn't play here: the page streams WebM.
          function refused(type) { return /mp4|av01|avc1|hev1|hvc1|mp4a/i.test(String(type || '')); }
          [window.MediaSource, window.ManagedMediaSource].forEach(function (MS) {
            if (!MS) return;
            var supported = MS.isTypeSupported;
            if (supported) MS.isTypeSupported = function (t) { return refused(t) ? false : supported.call(MS, t); };
            var add = MS.prototype.addSourceBuffer;
            MS.prototype.addSourceBuffer = function (type) {
              var sb = add.call(this, type);
              sb.__hypnosId = nextBuffer++;
              sb.__hypnosSource = this;
              post({ k: 'add', id: sb.__hypnosId, type: String(type) });
              return sb;
            };
          });
          if (navigator.mediaCapabilities && navigator.mediaCapabilities.decodingInfo) {
            var decodingInfo = navigator.mediaCapabilities.decodingInfo.bind(navigator.mediaCapabilities);
            navigator.mediaCapabilities.decodingInfo = function (c) {
              var type = (c && ((c.video && c.video.contentType) || (c.audio && c.audio.contentType))) || '';
              if (refused(type)) return Promise.resolve({ supported: false, smooth: false, powerEfficient: false });
              return decodingInfo(c);
            };
          }
          [window.SourceBuffer, window.ManagedSourceBuffer].forEach(function (SB) {
            if (!SB) return;
            var append = SB.prototype.appendBuffer;
            SB.prototype.appendBuffer = function (d) {
              if (!isAd(this) && !isOther() && this.__hypnosId) {
                try {
                  var bytes = d instanceof ArrayBuffer ? new Uint8Array(d) : new Uint8Array(d.buffer, d.byteOffset, d.byteLength);
                  var message = { k: 'data', id: this.__hypnosId, seq: ++seq };
                  var reader = new FileReader();
                  reader.onload = function () {
                    var url = reader.result;
                    message.b64 = url.slice(url.indexOf(',') + 1);
                    send(message);
                  };
                  reader.onerror = function () { send({ k: 'lost', seq: message.seq }); };
                  reader.readAsDataURL(new Blob([bytes.slice()]));
                } catch (e) {}
              }
              return append.call(this, d);
            };
            var abort = SB.prototype.abort;
            SB.prototype.abort = function () { post({ k: 'jump' }); return abort.call(this); };
          });
          document.addEventListener('seeking', function (e) {
            if (e.target && e.target.tagName === 'VIDEO') post({ k: 'jump' });
          }, true);
          var play = HTMLMediaElement.prototype.play;
          HTMLMediaElement.prototype.play = function () {
            this.muted = true;
            if (window.__hypnosHeld || isOther()) return Promise.resolve();
            return play.call(this);
          };
          if (hdr) {
            var matchMedia = window.matchMedia;
            window.matchMedia = function (q) {
              if (/dynamic-range\\s*:\\s*high/.test(String(q))) {
                return { matches: true, media: q, onchange: null, addListener: function () {}, removeListener: function () {},
                         addEventListener: function () {}, removeEventListener: function () {}, dispatchEvent: function () { return false; } };
              }
              return matchMedia.call(window, q);
            };
          }
          window.__hypnosStreamControl = {
            seek: function (t) { var p = player(); try { p.seekTo(t, true); } catch (e) { var v = document.querySelector('video'); if (v) v.currentTime = t; } },
            rate: function (r) {
              window.__hypnosRate = r;
              var p = player(), v = document.querySelector('video');
              try { p.setPlaybackRate(r); } catch (e) {}
              if (v) v.playbackRate = r;
            },
            hold: function (held) {
              window.__hypnosHeld = held;
              var p = player();
              try { if (held) p.pauseVideo(); else p.playVideo(); } catch (e) {}
            }
          };
        })('\(id.rawValue)', \(hdr))
        """
    }

    /// The page as it stands, keeping its player at its best quality and
    /// playing (unless held). `{s: waiting | unplayable | playing, …}`.
    private static let stateScript = """
    (function () {
      function text(r) {
        if (!r) return '';
        if (r.simpleText) return r.simpleText;
        return (r.runs || []).map(function (x) { return x.text; }).join('');
      }
      var response = window.ytInitialPlayerResponse;
      var status = response && response.playabilityStatus;
      if (status && status.status && status.status !== 'OK' && status.status !== 'LIVE_STREAM_OFFLINE') {
        var screen = status.errorScreen && status.errorScreen.playerErrorMessageRenderer;
        return JSON.stringify({ s: 'unplayable', reason: status.reason || text(screen && screen.reason) || text(screen && screen.subreason) });
      }
      var failure = document.querySelector('.ytp-error-content-wrap-reason');
      if (failure && failure.textContent.trim()) return JSON.stringify({ s: 'unplayable', reason: failure.textContent.trim() });
      var p = document.getElementById('movie_player');
      var v = document.querySelector('video');
      if (!p || !v) return JSON.stringify({ s: 'waiting' });
      var r = { s: 'playing' };
      try {
        var d = p.getVideoData();
        r.title = d.title; r.author = d.author; r.live = !!d.isLive;
      } catch (e) {}
      var details = (response && response.videoDetails) || {};
      if (!r.title) r.title = details.title;
      if (details.isLive) r.live = true;
      try { r.duration = p.getDuration(); } catch (e) {}
      if (!(r.duration > 0) && isFinite(v.duration)) r.duration = v.duration;
      r.t = v.currentTime; r.paused = v.paused; r.ended = v.ended;
      r.ad = window.__hypnosIsAdMedia ? window.__hypnosIsAdMedia(v.duration) : !!(p.classList && p.classList.contains('ad-showing'));
      if (r.ad) {
        // The page's own Skip, once it offers one.
        var skip = document.querySelector('.ytp-ad-skip-button-modern, .ytp-skip-ad-button, .ytp-ad-skip-button, .ytm-skip-ad-button');
        if (skip && skip.offsetParent !== null) { try { skip.click(); r.skipped = true; } catch (e) {} }
      }
      try {
        var levels = p.getAvailableQualityLevels() || [];
        var best = levels.filter(function (q) { return q !== 'auto'; })[0];
        if (best && p.getPlaybackQuality() !== best) p.setPlaybackQualityRange(best, best);
        r.q = p.getPlaybackQuality();
      } catch (e) {}
      if (v.paused && !v.ended && !window.__hypnosHeld) { try { p.mute(); p.playVideo(); } catch (e) {} }
      if (window.__hypnosRate && !r.ad && v.playbackRate !== window.__hypnosRate) v.playbackRate = window.__hypnosRate;
      r.rate = v.playbackRate;
      if (v.ended) window.__hypnosHeld = true;
      return JSON.stringify(r);
    })()
    """
}

extension YouTubePageStream: WKNavigationDelegate {
    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        loadError = (error as NSError).localizedDescription
    }
}

/// The message handler, without a strong reference back to the stream (the
/// user content controller keeps its handlers).
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var stream: YouTubePageStream?

    @MainActor init(_ stream: YouTubePageStream) {
        self.stream = stream
    }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated {
            if body["k"] as? String == "lost", let seq = body["seq"] as? Int {
                stream?.receive(["k": "skip", "seq": seq])
            } else {
                stream?.receive(body)
            }
        }
    }
}

/// One track's bytes, taken in order off the main actor.
private final class Feed: Sendable {
    enum Item: Sendable {
        case data(String)
        case jump
    }

    private let continuation: AsyncStream<Item>.Continuation

    init(track: MatroskaLiveTrack, name: String) {
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        self.continuation = continuation
        Task.detached(priority: .userInitiated) {
            var failed = false
            for await item in stream {
                switch item {
                case .data(let base64):
                    guard !failed, let data = Data(base64Encoded: base64) else { continue }
                    do {
                        try await track.append(data)
                    } catch {
                        failed = true
                        AppLogger.youtube.error("Page stream: the \(name, privacy: .public) stream didn't read: \(error.localizedDescription, privacy: .public)")
                    }
                case .jump:
                    await track.resetParser()
                }
            }
        }
    }

    func send(_ item: Item) { continuation.yield(item) }
    func finish() { continuation.finish() }
}

/// What the loopback server answers for one stream.
private final class Served: Sendable {
    let video: MatroskaLiveTrack
    let audio: MatroskaLiveTrack
    let duration: Double
    private let want: @Sendable (Double) -> Void
    private let state = Mutex(State())

    private struct State {
        var lastRequest = Date()
        /// Where the furthest video slot asked for ends.
        var askedUpTo: Double = 0
        /// The newest slot request of each track; only it may move the page
        /// (the player gave up on older ones when it seeked).
        var newest: [Bool: Int] = [:]
        var requestCount = 0
    }

    init(video: MatroskaLiveTrack, audio: MatroskaLiveTrack, duration: Double, want: @escaping @Sendable (Double) -> Void) {
        self.video = video
        self.audio = audio
        self.duration = duration
        self.want = want
    }

    var idleSeconds: TimeInterval { Date().timeIntervalSince(state.withLock { $0.lastRequest }) }
    var askedUpTo: Double { state.withLock { $0.askedUpTo } }

    private var slotCount: Int { max(1, Int((duration / 10).rounded(.up))) }

    func respond(_ path: String) async -> LoopbackHTTPServer.Response? {
        state.withLock { $0.lastRequest = Date() }
        switch path {
        case "video.m3u8": return playlist("v")
        case "audio.m3u8": return playlist("a")
        case "v-init.mp4": return await video.initSegment.map { .init(contentType: "video/mp4", body: $0) }
        case "a-init.mp4": return await audio.initSegment.map { .init(contentType: "audio/mp4", body: $0) }
        default:
            guard path.hasSuffix(".m4s"), path.count > 6, let k = Int(path.dropFirst(2).dropLast(4)),
                  k >= 0, k < slotCount else { return nil }
            let isVideo = path.hasPrefix("v-")
            let track = isVideo ? video : audio
            let start = Double(k) * 10
            let request = state.withLock { state -> Int in
                if isVideo { state.askedUpTo = max(state.askedUpTo, min(duration, start + 10)) }
                state.requestCount += 1
                state.newest[isVideo] = state.requestCount
                return state.requestCount
            }
            let clock = ContinuousClock()
            let deadline = clock.now + YouTubePageStream.slotWait
            var asked: ContinuousClock.Instant?
            while clock.now < deadline {
                do {
                    if let data = try await track.segment(slot: k, end: duration) {
                        return .init(contentType: isVideo ? "video/mp4" : "audio/mp4", body: data)
                    }
                } catch {
                    AppLogger.youtube.error("Page stream: slot \(k, privacy: .public) didn't cut: \(error.localizedDescription, privacy: .public)")
                    return nil
                }
                if asked.map({ clock.now - $0 > .seconds(8) }) ?? true,
                   state.withLock({ $0.newest[isVideo] == request }) {
                    asked = clock.now
                    want(start)
                }
                try? await Task.sleep(for: .milliseconds(150))
                state.withLock { $0.lastRequest = Date() }
            }
            AppLogger.youtube.error("Page stream: slot \(k, privacy: .public) (\(isVideo ? "video" : "audio", privacy: .public)) never came")
            return nil
        }
    }

    private func playlist(_ kind: String) -> LoopbackHTTPServer.Response {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-TARGETDURATION:10", "#EXT-X-PLAYLIST-TYPE:VOD",
                     "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-MAP:URI=\"\(kind)-init.mp4\""]
        for k in 0 ..< slotCount {
            lines.append(String(format: "#EXTINF:%.5f,", min(10, duration - Double(k) * 10)))
            lines.append("\(kind)-\(k).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return .init(contentType: "application/vnd.apple.mpegurl", body: Data((lines.joined(separator: "\n") + "\n").utf8))
    }
}

#endif
