/*
 Hypnos - Library feature: the current MediaServerLibrary, if any

 One place that turns "is Jellyfin configured, and how" into a
 `MediaServerLibrary` the Library tab can call — every platform's Library
 root view goes through this rather than each reaching into
 `FilmSession`/`JellyfinAuth` separately.
 */

import Foundation

@MainActor
enum LibraryService {
    /// The active library, or nil when no server is configured or the
    /// address doesn't parse. Built fresh each time rather than cached: a
    /// `JellyfinLibrary` is a cheap actor wrapper around a URL and a token,
    /// and rebuilding picks up a server/sign-in change immediately with no
    /// invalidation logic to get wrong.
    /// Whether the Library tab should exist at all: a server address plus
    /// something to authenticate with (a sign-in or an API key). Reads only
    /// observable state, so a tab bar built from it appears the moment a
    /// sign-in lands.
    static var isAvailable: Bool { current() != nil }

    /// Changes whenever the server or credentials do. Library screens key
    /// their load on it (`.task(id:)`) so a sign-in finishing after the tab
    /// appeared (first launch) reloads instead of leaving a stale error.
    static var configurationKey: String {
        let session = FilmSession.shared
        return [session.server, JellyfinAuth.shared.session?.accessToken ?? "", session.apiKey]
            .joined(separator: "\u{1F}")
    }

    static func current() -> JellyfinLibrary? {
        let session = FilmSession.shared
        let trimmed = session.server.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed),
              url.scheme != nil
        else { return nil }

        if let authSession = JellyfinAuth.shared.session {
            return JellyfinLibrary(baseURL: url, accessToken: authSession.accessToken, userId: authSession.userId)
        }
        guard !session.apiKey.isEmpty else { return nil }
        return JellyfinLibrary(baseURL: url, accessToken: session.apiKey, userId: nil)
    }

    static func makeMusicBackend() -> JellyfinMusicBackend? {
        guard let library = current(), let url = URL(string: FilmSession.shared.server.trimmingCharacters(in: .whitespaces).hasSuffix("/")
            ? String(FilmSession.shared.server.trimmingCharacters(in: .whitespaces).dropLast())
            : FilmSession.shared.server.trimmingCharacters(in: .whitespaces))
        else { return nil }
        let token = JellyfinAuth.shared.session?.accessToken ?? FilmSession.shared.apiKey
        return JellyfinMusicBackend(
            library: library,
            baseURL: url,
            token: token,
            userID: JellyfinAuth.shared.session?.userId,
            configurationKey: configurationKey
        )
    }
}
