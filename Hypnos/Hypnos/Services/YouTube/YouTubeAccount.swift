/*
 Hypnos - signing in to YouTube (sideload builds only: `HYPNOS_YOUTUBE`)

 The account lives in a web engine's cookies, the way it does in Safari, and
 nowhere else: no cookie is copied out, stored or sent by the app's own
 requests. On visionOS, iOS and macOS that is a WebKit data store of its own
 (the app's other web views never see it); on tvOS, which has no public
 WebKit, it is the shared cookie storage the private `UIWebView` uses. The
 mobile site's own scripts keep the cookies fresh, so the session lasts like
 a phone's would.

 Each device signs in for itself, or is handed an account once by a paired
 Convolution (Settings → YouTube → Transfer Sign-In): the giver signs in to a
 throwaway in-memory web session (`transferStore`), never to its own account,
 and sends that session's cookies over the peer channel, only when the
 receiver turned on Account Sync for it (`importSession`). The receiver owns
 the session from then on and the giver drops it, so it is never live on two
 devices: Google rotates a session's tokens per device, and two copies drift
 apart and sign each other out (the user, 2026-12-19). The giver's own
 account is never read or changed.

 Playback uses none of this, with one exception: `YouTubeInnertube.player`
 asks as YouTube's visionOS app, signed out, from its own ephemeral session,
 and only when that and the other clients can't play a video does
 `YouTubeMobilePlayer` open a page in this account (age-restricted and private
 videos need the account). That page plays the video, muted and hidden, and
 hands its player's media to the app (`YouTubePageStream`), or asks the
 player API from inside it; the cookies never leave the engine either way.
 The page stream does count as the account watching the video, as watching
 it in Safari would.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
import Observation
#if canImport(WebKit)
import WebKit
#endif

@MainActor
@Observable
final class YouTubeAccount {
    static let shared = YouTubeAccount()

    /// Session transfer between paired devices is switched off (2026-12-24): a transferred session
    /// goes stale on the receiver (Google rotates a session's tokens per device) and the Apple TV
    /// then answered LOGIN_REQUIRED while the app still said "signed in". The Apple TV signs in
    /// with a code instead (`YouTubeTVSignIn`); every other platform has a real browser and keeps
    /// its own session. The code stays so the feature can come back; every entry point checks this.
    nonisolated static let sessionTransferEnabled = false

    /// nil until the cookies have been looked at once.
    private(set) var isSignedIn: Bool?

    private init() {}

    /// Safari on an iPhone, as Safari 26 reports itself (the OS version in
    /// it is frozen at 18_6). The mobile site is only served to a phone.
    nonisolated static let userAgent: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/\(os.majorVersion).\(os.minorVersion) Mobile/15E148 Safari/604.1"
    }()

    /// YouTube's own "Sign in" link, landing back on the mobile site.
    nonisolated static let signInURL = URL(string:
        "https://accounts.google.com/ServiceLogin?service=youtube&uilel=3&passive=true"
            + "&continue=https%3A%2F%2Fm.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Dm"
            + "%26next%3Dhttps%253A%252F%252Fm.youtube.com%252F")!

    nonisolated static let homeURL = URL(string: "https://m.youtube.com/")!

    /// Whether a page is the mobile or desktop site itself (not the sign-in
    /// pages, and not `consent.youtube.com`).
    nonisolated static func isYouTubePage(_ url: URL?) -> Bool {
        url?.host == "m.youtube.com" || url?.host == "www.youtube.com"
    }

    #if canImport(WebKit)
    /// Fixed, so the same store is found on every launch.
    static let dataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "6B1C7E52-3F0A-4D7E-9A51-0C9E2D4B8F31")!)
    #endif

    /// Looks at the cookies again. The `SAPISID` cookies are set on
    /// `.youtube.com` once YouTube has taken the Google sign-in.
    @discardableResult
    func refresh() async -> Bool {
        let signedIn = await Self.cookies().contains { cookie in
            cookie.domain.hasSuffix("youtube.com")
                && (cookie.name == "SAPISID" || cookie.name == "__Secure-3PAPISID")
                && (cookie.expiresDate.map { $0 > Date() } ?? true)
        }
        if isSignedIn != signedIn {
            AppLogger.youtube.info("YouTube account: \(signedIn ? "signed in" : "signed out", privacy: .public)")
        }
        isSignedIn = signedIn
        return signedIn
    }

    /// The page itself said it isn't signed in (the session ended on
    /// Google's side, say), whatever the cookies suggest.
    func pageReportedSignedOut() {
        guard isSignedIn != false else { return }
        AppLogger.youtube.info("YouTube page reports it is signed out")
        isSignedIn = false
    }

    /// Forgets the session on this device. Google still lists it under the
    /// account's devices until it is removed there.
    func signOut() async {
        #if canImport(WebKit)
        await Self.dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        #else
        let storage = HTTPCookieStorage.shared
        for cookie in storage.cookies ?? [] where Self.isAccountDomain(cookie.domain) {
            storage.deleteCookie(cookie)
        }
        #endif
        isSignedIn = false
        AppLogger.youtube.info("YouTube account: signed out on this device")
    }

    nonisolated static func isAccountDomain(_ domain: String) -> Bool {
        domain.hasSuffix("youtube.com") || domain.hasSuffix("google.com") || domain.contains(".google.")
    }

    #if canImport(WebKit)
    /// A throwaway web session for signing in to hand the account to a paired device: in memory only
    /// (never on disk) and apart from `dataStore`, so this device's own session is never read, changed
    /// or signed out. Replaced by a fresh one once the account has been sent.
    private(set) static var transferStore = WKWebsiteDataStore.nonPersistent()

    static func resetTransferStore() { transferStore = WKWebsiteDataStore.nonPersistent() }

    /// The cookies of the throwaway session, once it is signed in; nil before.
    static func exportTransferSession() async -> PeerAccountSession? {
        let all = await transferStore.httpCookieStore.allCookies().filter { isAccountDomain($0.domain) }
        guard all.contains(where: { ($0.name == "SAPISID" || $0.name == "__Secure-3PAPISID") && ($0.expiresDate.map { $0 > Date() } ?? true) }) else { return nil }
        var session = PeerAccountSession(cookies: all.map { c in
            PeerAccountSession.Cookie(
                name: c.name, value: c.value, domain: c.domain, path: c.path, expires: c.expiresDate,
                isSecure: c.isSecure, isHTTPOnly: c.isHTTPOnly, sameSite: c.sameSitePolicy?.rawValue)
        })
        // The web-yt-dlp backend travels with the account when this device has one.
        let backend = YouTubeBackend.shared
        let endpoint = backend.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.isEmpty {
            session.backendEndpoint = endpoint
            if backend.hasToken { session.backendToken = backend.token }
        }
        return session
    }
    #endif

    /// Makes a paired device's account this device's own, replacing any it had: this device owns it from then on. Refuses a session that carries no
    /// sign-in cookie, and cookies for any domain but YouTube's and Google's. Returns whether it signed in.
    @discardableResult
    func importSession(_ session: PeerAccountSession) async -> Bool {
        guard Self.sessionTransferEnabled else { return false }
        let now = Date()
        let cookies: [HTTPCookie] = session.cookies.compactMap { c in
            guard Self.isAccountDomain(c.domain), c.expires.map({ $0 > now }) ?? true else { return nil }
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: c.name, .value: c.value, .domain: c.domain, .path: c.path.isEmpty ? "/" : c.path,
            ]
            if let expires = c.expires { props[.expires] = expires }
            if c.isSecure { props[.secure] = "TRUE" }
            if c.isHTTPOnly { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let sameSite = c.sameSite { props[.sameSitePolicy] = sameSite }
            return HTTPCookie(properties: props)
        }
        guard cookies.contains(where: { $0.name == "SAPISID" || $0.name == "__Secure-3PAPISID" }) else {
            AppLogger.youtube.info("YouTube account sync: the session held no sign-in")
            return false
        }
        // The old session goes first: stale cookies beside new ones would mix two sessions.
        for old in await Self.cookies() where Self.isAccountDomain(old.domain) { await Self.delete(old) }
        for cookie in cookies { await Self.set(cookie) }
        let signedIn = await refresh()
        if signedIn, let endpoint = session.backendEndpoint,
           let url = URL(string: endpoint), ["http", "https"].contains(url.scheme?.lowercased()) {
            YouTubeBackend.shared.endpoint = endpoint
            if let token = session.backendToken, !token.isEmpty { YouTubeBackend.shared.token = token }
        }
        AppLogger.youtube.info("YouTube account sync: took \(cookies.count, privacy: .public) cookies, \(signedIn ? "signed in" : "not signed in", privacy: .public)")
        return signedIn
    }

    private static func delete(_ cookie: HTTPCookie) async {
        #if canImport(WebKit)
        await dataStore.httpCookieStore.deleteCookie(cookie)
        #else
        HTTPCookieStorage.shared.deleteCookie(cookie)
        #endif
    }

    private static func set(_ cookie: HTTPCookie) async {
        #if canImport(WebKit)
        await dataStore.httpCookieStore.setCookie(cookie)
        #else
        HTTPCookieStorage.shared.setCookie(cookie)
        #endif
    }

    private static func cookies() async -> [HTTPCookie] {
        #if canImport(WebKit)
        await dataStore.httpCookieStore.allCookies()
        #else
        HTTPCookieStorage.shared.cookies ?? []
        #endif
    }
}

#endif
