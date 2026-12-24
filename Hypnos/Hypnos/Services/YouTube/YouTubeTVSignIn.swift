/*
 Hypnos - signing in to YouTube with a code, as a TV does (sideload builds only: `HYPNOS_YOUTUBE`)

 The Apple TV's web view can't sign in to Google, and a session sent from a paired device can go
 stale (the user, 2026-12-24: every play answered LOGIN_REQUIRED while the app still said "signed
 in"). This is the other way in: Google's device-code flow, the one a smart TV's YouTube app uses.
 The screen shows a short code; the person enters it at google.com/device on a phone and approves;
 the app polls for the token. It uses YouTube-on-TV's public OAuth client (the one yt-dlp has used),
 so the token is for the TV client only: it plays what the account may watch (age-restricted
 videos included) through the Samsung TV client's player request (`YouTubeInnertube.accountTVPlayer`).
 It gives no home page or subscriptions; those still come from the cookie session.

 Measured 2026-12-24 with a real account: the player answers OK with the token, for any user agent,
 but only with a visitor id, a signature timestamp and the Samsung client's values; the signed-out
 request for an age-restricted video answers LOGIN_REQUIRED. `TVHTML5_SIMPLY` answers nothing with
 a token, so surround (which asks that client and the signed-out Samsung one) never uses it.

 The refresh token lives in the Keychain, the access token (about an hour) in memory. Signing out
 revokes the refresh token at Google and forgets it.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
import Observation

@MainActor
@Observable
final class YouTubeTVSignIn {
    static let shared = YouTubeTVSignIn()

    enum State: Equatable {
        case idle
        /// Showing a code; `verificationURL` is where to enter it.
        case waiting(userCode: String, verificationURL: URL, expires: Date)
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Whether a refresh token is stored (the sign-in has been done and not signed out).
    private(set) var hasToken: Bool

    private var accessToken: (value: String, expires: Date)?
    private var polling: Task<Void, Never>?

    private init() {
        hasToken = KeychainStore.string(for: .youtubeTVRefreshToken) != nil
    }

    // YouTube on TV's public OAuth client, as yt-dlp's TV client uses it.
    private static let clientID = "861556708454-d6dlm3lh05idd8npek18k6be8ba3oc68.apps.googleusercontent.com"
    private static let clientSecret = "SboVhoG9s0rNafixCSGGKXAT"
    private static let scope = "https://www.googleapis.com/auth/youtube"

    private struct DeviceCode: Decodable {
        var device_code: String
        var user_code: String
        var expires_in: Int
        var interval: Int?
        var verification_url: String
    }

    private struct Token: Decodable {
        var access_token: String?
        var refresh_token: String?
        var expires_in: Int?
        var error: String?
    }

    // MARK: - Signing in

    /// Asks Google for a code and starts waiting for it to be approved.
    func start() {
        polling?.cancel()
        polling = Task { [weak self] in await self?.run() }
    }

    func cancel() {
        polling?.cancel()
        polling = nil
        if case .waiting = state { state = .idle }
    }

    private func run() async {
        do {
            try YouTubeConsent.require()
            let code: DeviceCode = try await Self.post(
                "https://www.youtube.com/o/oauth2/device/code",
                ["client_id": Self.clientID, "scope": Self.scope,
                 "device_id": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                 "device_model": "ytlr::"]
            )
            guard let url = URL(string: code.verification_url) else { throw URLError(.badURL) }
            let expires = Date().addingTimeInterval(TimeInterval(code.expires_in))
            state = .waiting(userCode: code.user_code, verificationURL: url, expires: expires)
            AppLogger.youtube.info("TV sign-in: waiting for a code to be approved")
            var interval = max(code.interval ?? 5, 3)
            while Date() < expires {
                try await Task.sleep(for: .seconds(interval))
                let token: Token = try await Self.post(
                    "https://www.youtube.com/o/oauth2/token",
                    ["client_id": Self.clientID, "client_secret": Self.clientSecret,
                     "code": code.device_code, "grant_type": "http://oauth.net/grant_type/device/1.0"]
                )
                if let access = token.access_token, let refresh = token.refresh_token {
                    _ = KeychainStore.set(refresh, for: .youtubeTVRefreshToken)
                    accessToken = (access, Date().addingTimeInterval(TimeInterval(token.expires_in ?? 3600) - 60))
                    hasToken = true
                    state = .idle
                    AppLogger.youtube.info("TV sign-in: signed in")
                    return
                }
                switch token.error {
                case "authorization_pending": continue
                case "slow_down": interval += 5
                case "access_denied": state = .failed(String(localized: "The request was declined.")); return
                default: state = .failed(String(localized: "Google didn't accept the code.")); return
                }
            }
            state = .failed(String(localized: "The code expired. Try again."))
        } catch is CancellationError {
            return
        } catch {
            AppLogger.youtube.error("TV sign-in failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Using it

    /// A current access token, refreshed when it has run out; nil when not signed in this way, or
    /// when Google no longer accepts the refresh token (which signs it out).
    func currentAccessToken() async -> String? {
        if let accessToken, accessToken.expires > Date() { return accessToken.value }
        guard let refresh = KeychainStore.string(for: .youtubeTVRefreshToken) else { return nil }
        do {
            let token: Token = try await Self.post(
                "https://www.youtube.com/o/oauth2/token",
                ["client_id": Self.clientID, "client_secret": Self.clientSecret,
                 "refresh_token": refresh, "grant_type": "refresh_token"]
            )
            if let access = token.access_token {
                accessToken = (access, Date().addingTimeInterval(TimeInterval(token.expires_in ?? 3600) - 60))
                return access
            }
            if token.error == "invalid_grant" || token.error == "unauthorized_client" {
                AppLogger.youtube.info("TV sign-in: Google no longer accepts the saved sign-in; forgetting it")
                forget()
            }
        } catch {
            AppLogger.youtube.error("TV sign-in: refresh failed: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    /// The player refused the token (LOGIN_REQUIRED with a Bearer): drop the cached access token so
    /// the next call refreshes; a refresh token that still works stays.
    func accessTokenWasRefused() { accessToken = nil }

    func signOut() async {
        cancel()
        if let refresh = KeychainStore.string(for: .youtubeTVRefreshToken),
           var components = URLComponents(string: "https://oauth2.googleapis.com/revoke") {
            components.queryItems = [URLQueryItem(name: "token", value: refresh)]
            if let url = components.url {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 10
                _ = try? await URLSession.shared.data(for: request)
            }
        }
        forget()
        AppLogger.youtube.info("TV sign-in: signed out")
    }

    private func forget() {
        _ = KeychainStore.remove(.youtubeTVRefreshToken)
        accessToken = nil
        hasToken = false
    }

    // MARK: - Transport

    private static func post<T: Decodable>(_ url: String, _ body: [String: String]) async throws -> T {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // The token endpoint answers 4xx with a JSON `error`, which is what is wanted.
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONDecoder().decode(T.self, from: data)
    }
}

#endif
