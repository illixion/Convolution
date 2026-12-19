/*
 Hypnos - the SubDL key, entered once

 The key is a free, low-value credential, so it isn't kept per device. With a Jellyfin server whose plugin is
 running, the server holds it (`SubdlSubtitles/Key`) and every device shares it:
 - a device with no key asks the server and keeps a copy in its Keychain;
 - a key entered on any device (Settings, or the finder's setup) is sent to the server;
 - a device that has a key the server lacks gives it to the server.
 Without a server or plugin nothing changes: the key stays in this device's Keychain. Best effort throughout: a
 server that can't be reached never blocks a search that has a local key.
 */

import Foundation

@MainActor
enum SubdlKeySync {
    /// This device's key, or "" .
    static var localKey: String { KeychainStore.string(for: .subdlAPIKey) ?? "" }

    /// Brings this device and the server in step; returns the key now held here ("" for none).
    /// Server key wins only when this device has none, so a key just typed is never overwritten.
    @discardableResult
    static func refresh() async -> String {
        let local = localKey
        guard let library = LibraryService.current(), let server = await library.subdlServerKey() else { return local }
        if local.isEmpty {
            if !server.isEmpty { _ = KeychainStore.set(server, for: .subdlAPIKey) }
            return server
        }
        if server.isEmpty { await library.setSubdlServerKey(local) }
        return local
    }

    /// Saves a key the viewer entered (empty removes it) here and on the server.
    static func save(_ key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = KeychainStore.set(trimmed.isEmpty ? nil : trimmed, for: .subdlAPIKey)
        if let library = LibraryService.current() { await library.setSubdlServerKey(trimmed) }
    }

    /// Whether a server holds the key (for the settings note); nil when there is no plugin to ask.
    static var hasServer: Bool { LibraryService.current() != nil }
}
