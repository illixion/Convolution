import Foundation
import RAVEWatch

/// Pushes Hypnos server configuration (Stash, Jellyfin) and Now Playing state
/// from the iOS app to the paired Apple Watch via `RAVEWatchSession`.
/// On non-iOS platforms (visionOS, tvOS, macOS), `RAVEWatchSession` is a no-op.
@MainActor
final class HypnosWatchSync {
    static let shared = HypnosWatchSync()

    enum ContextKey {
        static let stashServerURL = "hypnos.stashServerURL"
        static let stashAPIKey = "hypnos.stashAPIKey"
        static let jellyfinServerURL = "hypnos.jellyfinServerURL"
        static let jellyfinAccessToken = "hypnos.jellyfinAccessToken"
        static let jellyfinUserId = "hypnos.jellyfinUserId"
        static let nowPlaying = "hypnos.nowPlaying"
    }

    private var hasStarted = false

    private init() {}

    func start(
        stashServerURL: String,
        stashAPIKey: String,
        jellyfinServerURL: String?,
        jellyfinAccessToken: String?,
        jellyfinUserId: String?
    ) {
        let session = RAVEWatchSession.shared
        if !hasStarted {
            hasStarted = true
            session.start()
        }
        syncConfiguration(
            stashServerURL: stashServerURL,
            stashAPIKey: stashAPIKey,
            jellyfinServerURL: jellyfinServerURL,
            jellyfinAccessToken: jellyfinAccessToken,
            jellyfinUserId: jellyfinUserId
        )
    }

    func syncConfiguration(
        stashServerURL: String,
        stashAPIKey: String,
        jellyfinServerURL: String?,
        jellyfinAccessToken: String?,
        jellyfinUserId: String?
    ) {
        RAVEWatchSession.shared.updateContext { context in
            context[ContextKey.stashServerURL] = stashServerURL
            if !stashAPIKey.isEmpty {
                context[ContextKey.stashAPIKey] = stashAPIKey
            } else {
                context.removeValue(forKey: ContextKey.stashAPIKey)
            }
            if let jellyfinServerURL, !jellyfinServerURL.isEmpty {
                context[ContextKey.jellyfinServerURL] = jellyfinServerURL
            } else {
                context.removeValue(forKey: ContextKey.jellyfinServerURL)
            }
            if let jellyfinAccessToken, !jellyfinAccessToken.isEmpty {
                context[ContextKey.jellyfinAccessToken] = jellyfinAccessToken
            } else {
                context.removeValue(forKey: ContextKey.jellyfinAccessToken)
            }
            if let jellyfinUserId, !jellyfinUserId.isEmpty {
                context[ContextKey.jellyfinUserId] = jellyfinUserId
            } else {
                context.removeValue(forKey: ContextKey.jellyfinUserId)
            }
        }
    }

    func publishNowPlaying(_ snapshot: RAVEWatchNowPlaying?) {
        RAVEWatchSession.shared.updateContext { context in
            if let snapshot {
                context[ContextKey.nowPlaying] = snapshot.toDictionary()
            } else {
                context.removeValue(forKey: ContextKey.nowPlaying)
            }
        }
    }
}
