import DebugTrace
import Foundation
import RAVECompanion
#if canImport(UIKit)
import UIKit
#endif

/// A configured Vergence Compute Assist server (paired TLS-PSK or manual HTTP + bearer token).
/// Stored in priority order by `AnalysisServerStore`; index 0 is tried first.
struct AnalysisServer: Codable, Identifiable, Equatable, Sendable {
    struct PairedInfo: Codable, Equatable, Sendable {
        var deviceID: String
        var hostID: String
        var port: UInt16
        var grants: [String]
    }

    enum Kind: Codable, Equatable, Sendable {
        case paired(PairedInfo)
        case http(baseURL: String)
    }

    var id: String
    var name: String
    var kind: Kind
    var isEnabled: Bool = true
    /// Private LAN IPv4 addresses (wakeable on the same subnet via WoL / macwake).
    var lanAddresses: [String] = []
    /// Tailscale IPv4 addresses (`100.64.0.0/10`), auto-used away from home or when LAN is unreachable.
    var tailscaleAddresses: [String] = []
    /// Other saved hostnames/addresses (e.g. `.local` or custom DNS).
    var otherAddresses: [String] = []
    /// Hardware MAC addresses (`AA:BB:CC:DD:EE:FF`) for Wake-on-LAN magic packets.
    var macAddresses: [String] = []
    /// Server OS reported by `/v1/health` (`"macos"`, `"windows"`, `"linux"`).
    var platform: String?
    /// Whether to attempt Wake-on-LAN / macOS TCP-SYN wake when unreachable on the same LAN.
    var wakeEnabled: Bool = true

    var servicePort: UInt16 {
        switch kind {
        case .paired(let info): return info.port
        case .http(let baseURL):
            if let url = URL(string: baseURL), let p = url.port { return UInt16(p) }
            return baseURL.hasPrefix("https://") ? 443 : 8420
        }
    }

    var httpScheme: String {
        if case .http(let baseURL) = kind, baseURL.lowercased().hasPrefix("https://") { return "https" }
        return "http"
    }

    var allAddresses: [String] {
        var out: [String] = []
        var seen = Set<String>()
        for a in lanAddresses + tailscaleAddresses + otherAddresses where !a.isEmpty {
            if seen.insert(a).inserted { out.append(a) }
        }
        if case .http(let baseURL) = kind, let host = URL(string: baseURL)?.host(), !host.isEmpty {
            if seen.insert(host).inserted { out.append(host) }
        }
        return out
    }

    var keychainAccount: String { "analysisServer.\(id)" }

    /// Classifies raw addresses into `lanAddresses`, `tailscaleAddresses`, and `otherAddresses`.
    mutating func mergeAddresses(_ raw: [String], replacingLAN: Bool = false, replacingTailscale: Bool = false) {
        var lan = replacingLAN ? [] : lanAddresses
        var ts = replacingTailscale ? [] : tailscaleAddresses
        var other = otherAddresses
        for addr in raw.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
            if AnalysisLocalNetworks.isTailscale(addr) {
                if !ts.contains(addr) { ts.append(addr) }
            } else if AnalysisLocalNetworks.parseIPv4(addr) != nil {
                if !lan.contains(addr) { lan.append(addr) }
            } else {
                if !other.contains(addr) { other.append(addr) }
            }
        }
        lanAddresses = lan
        tailscaleAddresses = ts
        otherAddresses = other
    }
}

/// Persists the prioritized list of Compute Assist servers in `HypnosDefaults.store`,
/// with per-server tokens stored in `KeychainStore`. Migrates legacy single-server
/// pairing / HTTP settings transparently on first read.
enum AnalysisServerStore {
    static let serversKey = "analysisServers"
    private static let migratedKey = "analysisServersMigratedV1"

    static func servers() -> [AnalysisServer] {
        migrateLegacyIfNeeded()
        guard let data = HypnosDefaults.store.data(forKey: serversKey),
              let list = try? JSONDecoder().decode([AnalysisServer].self, from: data) else {
            return []
        }
        return list
    }

    static func enabledServers() -> [AnalysisServer] {
        servers().filter(\.isEnabled)
    }

    static func save(_ servers: [AnalysisServer]) {
        migrateLegacyIfNeeded()
        if let data = try? JSONEncoder().encode(servers) {
            HypnosDefaults.store.set(data, forKey: serversKey)
        }
    }

    static func upsert(_ server: AnalysisServer, token: String? = nil) {
        if let token, !token.isEmpty {
            KeychainStore.set(token, forDynamicAccount: server.keychainAccount)
        }
        var list = servers()
        if let idx = list.firstIndex(where: { $0.id == server.id }) {
            list[idx] = server
        } else {
            list.append(server)
        }
        save(list)
    }

    static func update(id: String, _ mutate: (inout AnalysisServer) -> Void) {
        var list = servers()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        var updated = list[idx]
        mutate(&updated)
        guard updated != list[idx] else { return }
        list[idx] = updated
        save(list)
    }

    static func remove(id: String) {
        var list = servers()
        if let server = list.first(where: { $0.id == id }) {
            KeychainStore.removeDynamicAccount(server.keychainAccount)
            AnalysisPairing.invalidateClient(serverID: id)
            // Keep legacy keys clean if the removed server was the migrated one.
            if case .paired = server.kind {
                HypnosDefaults.store.removeObject(forKey: AnalysisPairing.recordKey)
                KeychainStore.remove(.analysisCoordinatorPairingToken)
            }
        }
        list.removeAll { $0.id == id }
        save(list)
    }

    static func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var list = servers()
        let moving = source.sorted().map { list[$0] }
        for index in source.sorted(by: >) { list.remove(at: index) }
        let adjusted = destination - source.filter { $0 < destination }.count
        list.insert(contentsOf: moving, at: max(0, min(adjusted, list.count)))
        save(list)
    }

    static func move(id: String, by offset: Int) {
        var list = servers()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(list.count - 1, index + offset))
        guard target != index else { return }
        let item = list.remove(at: index)
        list.insert(item, at: target)
        save(list)
    }

    static func token(for server: AnalysisServer) -> String? {
        if let tok = KeychainStore.string(forDynamicAccount: server.keychainAccount), !tok.isEmpty {
            return tok
        }
        // Fallback to legacy keychain keys if migration copied metadata before token was unlocked.
        switch server.kind {
        case .paired:
            return KeychainStore.string(for: .analysisCoordinatorPairingToken)
        case .http:
            return KeychainStore.string(for: .analysisCoordinatorToken)
        }
    }

    private static func migrateLegacyIfNeeded() {
        guard !HypnosDefaults.store.bool(forKey: migratedKey) else { return }
        HypnosDefaults.store.set(true, forKey: migratedKey)
        // Don't overwrite if already populated.
        if let data = HypnosDefaults.store.data(forKey: serversKey),
           let existing = try? JSONDecoder().decode([AnalysisServer].self, from: data),
           !existing.isEmpty {
            return
        }
        var migrated: [AnalysisServer] = []
        if let legacy = AnalysisPairing.legacyRecord(),
           let token = KeychainStore.string(for: .analysisCoordinatorPairingToken), !token.isEmpty {
            let id = legacy.hostID.isEmpty ? UUID().uuidString : legacy.hostID
            var server = AnalysisServer(
                id: id,
                name: legacy.hostName.isEmpty ? "Vergence" : legacy.hostName,
                kind: .paired(.init(deviceID: legacy.deviceID, hostID: legacy.hostID, port: legacy.port, grants: legacy.grants))
            )
            server.mergeAddresses(legacy.addresses)
            KeychainStore.set(token, forDynamicAccount: server.keychainAccount)
            migrated.append(server)
        }
        if let urlText = HypnosDefaults.store.string(forKey: AnalysisCoordinator.urlKey)?.trimmingCharacters(in: .whitespaces),
           !urlText.isEmpty, let url = URL(string: urlText), url.scheme == "http" || url.scheme == "https",
           let token = KeychainStore.string(for: .analysisCoordinatorToken), !token.isEmpty {
            let host = url.host() ?? "Analysis Server"
            var server = AnalysisServer(id: "http-\(host)", name: host, kind: .http(baseURL: urlText))
            server.mergeAddresses([host])
            KeychainStore.set(token, forDynamicAccount: server.keychainAccount)
            migrated.append(server)
        }
        if !migrated.isEmpty, let data = try? JSONEncoder().encode(migrated) {
            HypnosDefaults.store.set(data, forKey: serversKey)
            AppLogger.settings.info("Migrated \(migrated.count, privacy: .public) legacy analysis server(s) to multi-server store")
        }
    }
}

/// Pairing with a Vergence analysis coordinator (`vergenced pair`, or the
/// Vergence desktop app's Headsets tab) with RAVECompanion's six-digit
/// comparison, and the paired channel it gives: the coordinator's HTTP API
/// over TLS 1.2 with an external PSK on port 8421, keyed from the token the
/// pairing minted for this device.
enum AnalysisPairing {
    /// Vergence's own namespace, so Longwave's companion never answers.
    static let namespace = RAVECompanionNamespace(serviceStem: "vergence", labelPrefix: "Vergence", urlScheme: "vergence",
                                                  defaultPairPort: 4869, hostAppName: "Vergence")
    /// The API channel: PSK identity `VergenceAPI/v1/<device id>`,
    /// PSK = HKDF-SHA256(token, "Vergence-API-PSK-v1", "psk").
    static let channel = RAVECompanionChannel(identityBase: "VergenceAPI/v1", salt: "Vergence-API-PSK-v1")
    static let defaultPort: UInt16 = 8421

    static let recordKey = "analysisCoordinatorPairing"
    static let deviceIDKey = "analysisCoordinatorDeviceID"

    /// What a coordinator may let this device do; a headset asks for `play`.
    enum Grant: String, Codable, Hashable, Sendable { case play, work, admin }

    /// Legacy single-server pairing record (kept for automatic migration).
    struct Record: Codable, Equatable, Sendable {
        var deviceID: String
        var hostID: String
        var hostName: String
        var addresses: [String]
        var port: UInt16
        var grants: [String]
    }

    /// This device's identity towards coordinators: random, kept in defaults.
    static var deviceID: String { RAVECompanionLocator.persistentDeviceID(key: deviceIDKey) }

    @MainActor static var deviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    static func legacyRecord() -> Record? {
        guard let data = HypnosDefaults.store.data(forKey: recordKey) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    /// A paired HTTP client for `server`, optionally pinned to `preferredHost` (the route that
    /// just answered on LAN or Tailscale).
    static func client(for server: AnalysisServer, preferredHost: String? = nil) -> RAVECompanionHTTPClient? {
        guard case .paired(let info) = server.kind,
              let token = AnalysisServerStore.token(for: server), !token.isEmpty else { return nil }
        var hosts: [String] = []
        if let preferredHost, !preferredHost.isEmpty { hosts.append(preferredHost) }
        for addr in server.allAddresses where !hosts.contains(addr) { hosts.append(addr) }
        guard !hosts.isEmpty else { return nil }
        return Clients.shared.client(serverID: server.id, deviceID: info.deviceID, hosts: hosts, port: info.port, token: token)
    }

    static func invalidateClient(serverID: String) {
        Clients.shared.remove(serverID: serverID)
    }

    /// Saves a newly paired server into `AnalysisServerStore` (updating in-place if the same
    /// `hostID` was already paired, otherwise appending at the end of the priority list).
    @discardableResult
    static func save(_ grant: RAVEPairingGrant, deviceID: String, connectedAddress: String?) -> AnalysisServer {
        var addresses = [connectedAddress].compactMap { $0 } + grant.addresses
        var seen = Set<String>()
        addresses = addresses.filter { seen.insert($0).inserted }

        let id = grant.macID.isEmpty ? UUID().uuidString : grant.macID
        let existing = AnalysisServerStore.servers().first(where: { $0.id == id })
        var server = existing ?? AnalysisServer(
            id: id,
            name: grant.macName.isEmpty ? "Vergence" : grant.macName,
            kind: .paired(.init(deviceID: deviceID, hostID: grant.macID, port: defaultPort, grants: grant.grants ?? []))
        )
        if !grant.macName.isEmpty { server.name = grant.macName }
        server.kind = .paired(.init(deviceID: deviceID, hostID: grant.macID, port: defaultPort, grants: grant.grants ?? []))
        server.mergeAddresses(addresses)
        AnalysisServerStore.upsert(server, token: grant.token)
        invalidateClient(serverID: server.id)
        AppLogger.settings.info("Paired with an analysis server (\(addresses.count, privacy: .public) addresses)")
        return server
    }

    /// What to dial for pairing: a pasted `vergence://pair?…` link, or an
    /// address typed as it is (`192.168.1.20`, `100.120.197.67`, `studio.local`,
    /// with or without `http://` or a port, which pairing doesn't use).
    static func link(from text: String) -> RAVECompanionPairLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let link = RAVECompanionPairLink(namespace, url: url) { return link }
        var host = trimmed
        if let url = URL(string: trimmed), url.scheme != nil, let urlHost = url.host() { host = urlHost }
        if host.hasPrefix("[") { host = String(host.dropFirst().prefix { $0 != "]" }) }
        else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        guard !host.isEmpty, !host.contains("/"), !host.contains(" ") else { return nil }
        return RAVECompanionPairLink(namespace, macID: "", name: "", addresses: [host])
    }

    /// Keeps one HTTP client per `(serverID, routeKey)` so keep-alive connections are reused
    /// across requests to multiple servers.
    private final class Clients: @unchecked Sendable {
        static let shared = Clients()
        private let lock = NSLock()
        private var clients: [String: (key: String, client: RAVECompanionHTTPClient)] = [:]

        func client(serverID: String, deviceID: String, hosts: [String], port: UInt16, token: String) -> RAVECompanionHTTPClient {
            let key = "\(deviceID)|\(hosts.joined(separator: ","))|\(port)|\(token.hashValue)"
            var replaced: RAVECompanionHTTPClient?
            let result: RAVECompanionHTTPClient = lock.withLock {
                if let entry = clients[serverID], entry.key == key { return entry.client }
                replaced = clients[serverID]?.client
                let client = RAVECompanionHTTPClient(
                    channel: channel,
                    credential: RAVECompanionCredential(token: token, deviceID: deviceID),
                    hosts: hosts,
                    port: port,
                    timeout: .seconds(15)
                )
                clients[serverID] = (key, client)
                return client
            }
            if let replaced { Task { await replaced.closeAll() } }
            return result
        }

        func remove(serverID: String) {
            let old = lock.withLock { clients.removeValue(forKey: serverID)?.client }
            if let old { Task { await old.closeAll() } }
        }

        func removeAll() {
            let old = lock.withLock { () -> [RAVECompanionHTTPClient] in
                defer { clients.removeAll() }
                return clients.values.map(\.client)
            }
            for client in old { Task { await client.closeAll() } }
        }
    }
}
