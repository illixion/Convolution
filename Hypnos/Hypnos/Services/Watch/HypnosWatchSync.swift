import Foundation
import RAVEWatch

/// Transfers configured server URLs and credentials (Stash, Jellyfin) to a
/// paired Apple Watch after the user opts in (never syncs by default, matching
/// Worldcast's `WatchConfigurationSync` model), and doubles as the phone-side
/// half of the Watch's iPhone remote control: publishing Now Playing snapshots
/// via application context and handling live transport commands.
///
/// On non-iOS platforms (visionOS, tvOS, macOS), `RAVEWatchSession` is a no-op.
@MainActor
final class HypnosWatchSync {
    static let shared = HypnosWatchSync()

    static let enabledKey = "hypnos.syncServerToWatch"

    enum ContextKey {
        static let stashServerURL = "hypnos.stashServerURL"
        static let stashAPIKey = "hypnos.stashAPIKey"
        static let jellyfinServerURL = "hypnos.jellyfinServerURL"
        static let jellyfinAccessToken = "hypnos.jellyfinAccessToken"
        static let jellyfinUserId = "hypnos.jellyfinUserId"
        static let nowPlaying = "hypnos.nowPlaying"
    }

    weak var appModel: AppModel?
    private var hasStarted = false

    private init() {}

    var isEnabled: Bool {
        HypnosDefaults.store.bool(forKey: Self.enabledKey)
    }

    func start(appModel: AppModel) {
        self.appModel = appModel
        let session = RAVEWatchSession.shared
        if !hasStarted {
            hasStarted = true
            session.onReachabilityChanged = { [weak self] _ in
                self?.syncIfEnabled()
            }
            session.onMessage = { [weak self] message in
                await self?.handle(message: message) ?? ["ok": false]
            }
            session.start()
        }
        syncIfEnabled()
    }

    /// Pushes current Stash and Jellyfin server URLs and credentials to the
    /// paired Watch if the user has opted in via Settings.
    func syncIfEnabled() {
        guard isEnabled else { return }
        let stashURL = appModel?.stashServerURL ?? HypnosDefaults.store.string(forKey: "stashServerURL") ?? ""
        let stashKey = appModel?.stashAPIKey ?? KeychainStore.string(for: .stashAPIKey) ?? ""
        let jellyfinURL = FilmSession.shared.server.trimmingCharacters(in: .whitespacesAndNewlines)
        let jfSession = JellyfinAuth.shared.session
        syncConfiguration(
            stashServerURL: stashURL,
            stashAPIKey: stashKey,
            jellyfinServerURL: jellyfinURL.isEmpty ? nil : jellyfinURL,
            jellyfinAccessToken: jfSession?.accessToken,
            jellyfinUserId: jfSession?.userId
        )
    }

    /// Clears all synced server URLs and credentials from the Watch application
    /// context (called when the user disables Watch sync).
    func clearConfiguration() {
        RAVEWatchSession.shared.updateContext { context in
            context[ContextKey.stashServerURL] = ""
            context.removeValue(forKey: ContextKey.stashAPIKey)
            context[ContextKey.jellyfinServerURL] = ""
            context.removeValue(forKey: ContextKey.jellyfinAccessToken)
            context.removeValue(forKey: ContextKey.jellyfinUserId)
        }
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

    // MARK: - Now Playing snapshot (phone → watch)

    func publishNowPlaying(_ snapshot: RAVEWatchNowPlaying?) {
        RAVEWatchSession.shared.updateContext { context in
            if let snapshot {
                context[ContextKey.nowPlaying] = snapshot.toDictionary()
            } else {
                context.removeValue(forKey: ContextKey.nowPlaying)
            }
        }
    }

    func clearNowPlaying() {
        publishNowPlaying(nil)
    }

    // MARK: - Transport commands (watch → phone)

    private func handle(message: [String: Any]) async -> [String: Any] {
        guard let cmd = message["cmd"] as? String else { return ["ok": false] }
        let music = JellyfinMusicSession.shared
        switch cmd {
        case "play":
            if !music.isPlaying { music.toggle() }
        case "pause":
            music.pause()
        case "toggle":
            music.toggle()
        case "next":
            music.next()
        case "previous":
            music.previous()
        case "seek":
            if let to = message["to"] as? Double {
                music.seek(to: to)
            }
        case "requestState":
            syncIfEnabled()
        default:
            return ["ok": false]
        }
        return ["ok": true]
    }
}
