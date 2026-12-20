import DebugTrace
import Foundation
import Network
import RAVECompanion
import RAVEMedia
import VergenceApple

/// Which media source an analysis coordinator tracks a title under.
enum AnalysisSource: Hashable, Sendable {
    case jellyfin(id: String)
    case stash(id: String)
    case youtube(id: String)

    var server: String {
        switch self {
        case .jellyfin: "jellyfin"
        case .stash: "stash"
        case .youtube: "youtube"
        }
    }

    var id: String {
        switch self {
        case .jellyfin(let id), .stash(let id), .youtube(let id): id
        }
    }

    var cacheKey: String { "\(server)/\(id)" }
}

/// What the app knows of a Jellyfin or Stash item for a coordinator that holds no
/// media credentials (`JellyfinLibrary.analysisMedia`, `StashAPIClient.analysisMedia`),
/// kept for the session so each playhead report doesn't ask the server again. A miss
/// (no server signed in, an unreachable server) is retried after a minute.
actor AnalysisMediaCache {
    static let shared = AnalysisMediaCache()
    private var found: [String: [String: any Sendable]] = [:]
    private var missedAt: [String: Date] = [:]

    func media(for source: AnalysisSource, stashClient: StashAPIClient? = nil,
               stereoFallback: StereoscopicFormat? = nil) async -> [String: any Sendable]? {
        let key = source.cacheKey
        if let hit = found[key] { return hit }
        if let missed = missedAt[key], Date().timeIntervalSince(missed) < 60 { return nil }
        let fetched: [String: any Sendable]?
        switch source {
        case .jellyfin(let itemId):
            let library = await MainActor.run { LibraryService.current() }
            fetched = await library?.analysisMedia(itemId: itemId)
        case .stash(let sceneId):
            fetched = await stashClient?.analysisMedia(sceneId: sceneId, stereoFallback: stereoFallback)
        case .youtube:
            // YouTube always supplies its rendition's metadata directly with the report.
            return nil
        }
        if let fetched {
            found[key] = fetched
            missedAt[key] = nil
            return fetched
        }
        missedAt[key] = Date()
        return nil
    }
}

/// A Vergence analysis coordinator (`vergenced`): a service on the home
/// server or a desktop that hands a title's analysis to worker machines in
/// 2 s pieces and serves the results while they are made, nearest the
/// playhead first (`docs/plans/analysis-workers.md`). Convolution tells it
/// where it is playing and reads 10 s chunks, partial ones included, so a
/// 3D title's Smooth Motion fields arrive while it plays instead of after a
/// night's analysis.
///
/// Two ways to reach it, set in Settings: **paired** (`AnalysisPairing`: the
/// API over TLS-PSK on port 8421, keyed from the pairing, nothing secret on
/// the wire), which wins when present, or an **address and token** (plain
/// HTTP, the token in the Keychain). Works across Jellyfin, Stash, and YouTube.
///
/// The coordinator holds no media keys of its own. When a stream starts, a
/// paired (or loopback) device hands it this device's server sign-in or
/// ephemeral stream URL (`handOver`), which it keeps in memory only for its
/// workers; plain HTTP across a network never carries either.
struct AnalysisCoordinator: Sendable {
    enum Transport: Sendable {
        case http(baseURL: URL, token: String)
        case paired(RAVECompanionHTTPClient)

        /// Credentials and ephemeral stream URLs travel only over paired TLS-PSK
        /// or loopback HTTP, matching `vergenced`'s `Caller::secure()`.
        var isSecure: Bool {
            switch self {
            case .paired: true
            case .http(let baseURL, _):
                baseURL.host == "127.0.0.1" || baseURL.host == "localhost" || baseURL.host == "::1"
            }
        }
    }

    /// Optional per-request metadata and auth supplied by the caller (used for
    /// Stash credentials and YouTube's rendition metadata + ephemeral stream URL).
    struct Payload: Sendable {
        var media: [String: any Sendable]?
        var credentials: [String: [String: any Sendable]]?
        var stream: [String: any Sendable]?
        var stashClient: StashAPIClient?
        var stereoFallback: StereoscopicFormat?
        var maxAheadSeconds: Double?
        /// An opt-in stream can be toggled twice on the same title while its
        /// last stop is still in flight.
        var playbackSession: UUID?
    }

    let transport: Transport
    /// This device among the coordinator's players.
    let player: String
    /// The server record's id and name, for logging and status.
    let serverID: String
    let serverName: String

    static let urlKey = "analysisCoordinatorURL"
    static let playerKey = "analysisCoordinatorPlayer"
    static let smoothMotion3D = "smooth-motion-3d"
    /// Smooth Motion for a 2D title (flat or AI 3D): the whole picture's flow,
    /// RIFE at 960×576 on a worker.
    static let smoothMotion2D = "smooth-motion-2d"
    /// AI 3D's depth for a 2D title, made by the offline pipeline with a
    /// larger model than the headset runs (`AnalysisDepthTrack`).
    static let aiDepth = "ai-3d-depth"
    /// AI HDR for an SDR title: a gain grid per frame (`GainGridPlayback`).
    static let aiHDR = "ai-hdr"
    /// Furthest ahead of the playhead Compute Assist pre-processes (2 minutes),
    /// so closing a video early doesn't waste compute on the rest of it.
    static let maxAheadSeconds: Double = 120

    /// What `/v1/health` reports for route & wake auto-discovery.
    struct HealthInfo: Decodable, Sendable {
        let service: String?
        let version: String?
        let platform: String?
        let hostId: String?
        let hostName: String?
        let pairedPort: UInt16?
        let httpPort: UInt16?
        let lan: [String]?
        let tailscale: [String]?
        let macs: [String]?
        /// Whether it turns pictures into 3D Gaussians (`POST /v1/splat`, SHARP): AI 3D photos.
        let splat: Bool?
    }

    /// Synchronous check returning the highest-priority enabled server, or nil when none are set.
    /// For actual playback, prefer `await AnalysisCoordinator.resolve()` which handles priority
    /// failover, LAN vs Tailscale route selection, and Wake-on-LAN / macOS TCP-SYN wake.
    static func current() -> AnalysisCoordinator? {
        for server in AnalysisServerStore.enabledServers() {
            if let coord = make(for: server, preferredHost: nil) { return coord }
        }
        return nil
    }

    /// Resolves the highest-priority reachable server, preferring same-LAN, then Tailscale,
    /// then waking sleeping LAN hosts (WoL magic packet + macOS TCP-SYN knock), falling through
    /// to lower-priority servers if unreachable. Concurrent calls share one resolution pass.
    static func resolve(forceRefresh: Bool = false) async -> AnalysisCoordinator? {
        await AnalysisServerResolver.shared.resolve(forceRefresh: forceRefresh)
    }

    /// Checks a specific server (trying LAN, Tailscale, and WoL/macwake on LAN if enabled),
    /// refreshes its stored routes/MACs from `/v1/health`, and returns a user-facing summary.
    static func checkServer(_ server: AnalysisServer) async -> (ok: Bool, route: String?, message: String) {
        await AnalysisServerResolver.shared.checkSingle(server)
    }

    static func make(for server: AnalysisServer, preferredHost: String?) -> AnalysisCoordinator? {
        switch server.kind {
        case .paired:
            guard let client = AnalysisPairing.client(for: server, preferredHost: preferredHost) else { return nil }
            return AnalysisCoordinator(transport: .paired(client), player: playerID(), serverID: server.id, serverName: server.name)
        case .http(let baseURL):
            guard let token = AnalysisServerStore.token(for: server), !token.isEmpty else { return nil }
            let url: URL?
            if let preferredHost, !preferredHost.isEmpty, var comps = URLComponents(string: baseURL) {
                comps.host = preferredHost
                url = comps.url
            } else {
                url = URL(string: baseURL)
            }
            guard let url, url.scheme == "http" || url.scheme == "https" else { return nil }
            return AnalysisCoordinator(transport: .http(baseURL: url, token: token), player: playerID(), serverID: server.id, serverName: server.name)
        }
    }

    /// A picture as 3D Gaussians (`POST /v1/splat`): `picture` is an encoded image the host can
    /// read (JPEG, HEIC), already no larger than SHARP's 1536-pixel input; the answer is a
    /// `GaussianSplatScene` (`.vspl`, ~40 MB). Several seconds: the model may have to load first.
    func splat(picture: Data) async throws -> Data {
        let timeout: Duration = .seconds(120)
        switch transport {
        case .paired(let client):
            let response = try await client.send("POST", "/v1/splat", headers: ["Content-Type": "application/octet-stream"],
                                                 body: picture, timeout: timeout)
            guard response.status == 200 else { throw Failure.http(response.status) }
            return response.body
        case .http(let baseURL, let token):
            var request = URLRequest(url: baseURL.appending(path: "v1/splat"))
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 120
            request.httpBody = picture
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else { throw Failure.http(status) }
            return data
        }
    }

    /// Fetches `/v1/health` to discover/refresh LAN, Tailscale, MAC, and platform metadata.
    func health() async throws -> HealthInfo {
        let reply = try await send("GET", "v1/health")
        guard reply.status == 200 else { throw Failure.http(reply.status) }
        return try JSONDecoder().decode(HealthInfo.self, from: reply.body)
    }

    private static func playerID() -> String {
        if let id = HypnosDefaults.store.string(forKey: playerKey) { return id }
        let id = UUID().uuidString
        HypnosDefaults.store.set(id, forKey: playerKey)
        return id
    }

    /// What the coordinator says about a title.
    struct Status: Decodable, Sendable {
        let state: String
        let chunkSeconds: Double
        let chunks: Int
        let frameRate: Double
        let piecesDone: Int
        let pieces: Int
    }

    enum Failure: Error {
        case http(Int)
        /// None of the chunk is ready yet.
        case notReady
    }

    /// A response, whichever way it came.
    struct Reply: Sendable {
        let status: Int
        /// Header names lowercased.
        let headers: [String: String]
        let body: Data
    }

    /// One request; `path` has no leading slash.
    func send(_ method: String, _ path: String, json: [String: any Sendable]? = nil) async throws -> Reply {
        let body = try json.map { try JSONSerialization.data(withJSONObject: $0) }
        switch transport {
        case .paired(let client):
            let headers = body == nil ? [:] : ["Content-Type": "application/json"]
            let response = try await client.send(method, "/" + path, headers: headers, body: body)
            return Reply(status: response.status, headers: response.headers, body: response.body)
        case .http(let baseURL, let token):
            var request = URLRequest(url: baseURL.appending(path: path))
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 15
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (name, value) in http?.allHeaderFields ?? [:] {
                if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
            }
            return Reply(status: http?.statusCode ?? -1, headers: headers, body: data)
        }
    }

    /// Says where this device is playing `source`, which queues the title
    /// (bounded to `maxAheadSeconds` ahead of the playhead) and puts the pieces
    /// around `seconds` first. Throws for a title it won't work on (not stereo,
    /// a disc, a server it doesn't know).
    /// - Parameter handOver: a stream is starting: also hand the coordinator this device's
    ///   server sign-in or ephemeral stream URL, which it holds in memory only (forgotten
    ///   12 hours after the last stream, or when it quits) so its workers can read the title.
    ///   Only on a secure channel (paired TLS-PSK or loopback).
    @discardableResult
    func playing(source: AnalysisSource, seconds: Double, rate: Double = 1,
                 workload: String = smoothMotion3D, handOver: Bool = false,
                 payload: Payload? = nil) async throws -> Status {
        var body: [String: any Sendable] = [
            "server": source.server, "id": source.id, "workload": workload,
            "seconds": max(seconds, 0), "rate": rate, "player": playerName(for: workload, session: payload?.playbackSession),
            "maxAheadSeconds": payload?.maxAheadSeconds ?? Self.maxAheadSeconds,
        ]
        // A coordinator with no server key describes nothing itself and takes
        // this; one with a key ignores it.
        if let media = payload?.media {
            body["media"] = media
        } else if let media = await AnalysisMediaCache.shared.media(
            for: source,
            stashClient: payload?.stashClient,
            stereoFallback: payload?.stereoFallback
        ) {
            body["media"] = media
        }
        if handOver, transport.isSecure {
            if let credentials = payload?.credentials, !credentials.isEmpty {
                body["credentials"] = credentials
            } else if case .jellyfin = source,
                      let credential = await MainActor.run(body: { LibraryService.current()?.analysisCredential }) {
                body["credentials"] = ["jellyfin": credential]
            }
            if let stream = payload?.stream {
                body["stream"] = stream
            }
        }
        let reply = try await send("POST", "v1/playing", json: body)
        guard reply.status == 200 else { throw Failure.http(reply.status) }
        return try JSONDecoder().decode(Status.self, from: reply.body)
    }

    /// This device stopped playing `source` for `workload`. Including `id` and
    /// `workload` ensures a late stop from a previous video can't cancel a newly
    /// opened video's playhead on the coordinator.
    func stopped(source: AnalysisSource = .jellyfin(id: ""), workload: String = smoothMotion3D,
                 session: UUID? = nil) async {
        _ = try? await send("POST", "v1/playing", json: [
            "server": source.server, "id": source.id, "workload": workload,
            "seconds": 0, "player": playerName(for: workload, session: session), "stopped": true,
        ])
    }

    /// The coordinator keeps one playhead per player name, and AI 3D plays one
    /// title with several workloads at once (fields, depth, gain grids), so each
    /// reports under its own name; otherwise one would overwrite or stop the
    /// others. The Quest port names them the same way.
    private func playerName(for workload: String, session: UUID?) -> String {
        let name = "\(player)/\(workload)"
        return session.map { "\(name)/\($0.uuidString)" } ?? name
    }

    /// Whether the coordinator answers and lets this device play (a check for Settings).
    func check() async throws -> Bool {
        let reply = try await send("GET", "v1/titles/jellyfin/check/\(Self.smoothMotion3D)")
        return reply.status == 404 || reply.status == 200
    }

    /// Chunk `index` of a title's track for `workload`, whole or not.
    func chunk(source: AnalysisSource, index: Int, workload: String = smoothMotion3D) async throws -> StreamingAnalysisChunk {
        let reply = try await send("GET", "v1/titles/\(source.server)/\(source.id)/\(workload)/chunks/\(index)")
        switch reply.status {
        case 200:
            return StreamingAnalysisChunk(data: reply.body, isComplete: reply.headers["vergence-chunk-complete"] != "false")
        case 404: throw StreamingAnalysisNotReady()
        case let status: throw Failure.http(status)
        }
    }
}

/// Tells the coordinator where the player is, from the playheads the field
/// lookup hears every frame: every few seconds while playing, at once after
/// a seek, and that it stopped when the track is let go.
final class AnalysisPlayheadReporter: @unchecked Sendable {
    private let coordinator: AnalysisCoordinator
    private let source: AnalysisSource
    private let workload: String
    private let payload: AnalysisCoordinator.Payload?
    private let lock = NSLock()
    private var lastSent: (seconds: Double, at: Date)?
    private var sending = false
    /// How often a steady playhead is reported (the coordinator forgets one after 20 s).
    private static let interval: TimeInterval = 5
    /// A playhead this far from where the last report says it should be is a seek.
    private static let seekSeconds = 3.0

    init(coordinator: AnalysisCoordinator, source: AnalysisSource, workload: String = AnalysisCoordinator.smoothMotion3D,
         startSeconds: Double, payload: AnalysisCoordinator.Payload? = nil) {
        self.coordinator = coordinator
        self.source = source
        self.workload = workload
        self.payload = payload
        lastSent = (startSeconds, Date())
    }

    deinit {
        let coordinator = coordinator, source = source, workload = workload, session = payload?.playbackSession
        Task.detached(priority: .utility) { await coordinator.stopped(source: source, workload: workload, session: session) }
    }

    /// Called on the player's thread for every frame; sends only now and then.
    func note(_ seconds: Double) {
        lock.lock()
        let now = Date()
        var due = true
        if let last = lastSent {
            let elapsed = now.timeIntervalSince(last.at)
            let expected = last.seconds + elapsed
            due = elapsed >= Self.interval || abs(seconds - expected) > Self.seekSeconds
        }
        guard due, !sending else { lock.unlock(); return }
        sending = true
        lastSent = (seconds, now)
        lock.unlock()
        let coordinator = coordinator, source = source, workload = workload, payload = payload
        Task.detached(priority: .utility) { [self] in
            do {
                try await coordinator.playing(source: source, seconds: seconds, workload: workload, payload: payload)
            } catch {
                AppLogger.filmPlayer.info("Analysis server (\(workload, privacy: .public)): didn't take the playhead (\(error.logCode, privacy: .public))")
            }
            finishedSending()
        }
    }

    private func finishedSending() {
        lock.lock()
        sending = false
        lock.unlock()
    }
}

/// Coalesces multi-server resolution across concurrent workloads (`smooth-motion-2d`,
/// `ai-3d-depth`, `ai-hdr`) and implements Apparition-style route selection:
/// 1. Same-LAN addresses (lowest latency),
/// 2. Tailscale addresses (`100.64.0.0/10`, auto-detected when away from home or LAN down),
/// 3. Saved fallback addresses,
/// 4. If unreachable and on the same LAN, WoL magic packet + macOS TCP-SYN wake (`macwake`),
/// 5. Otherwise fall through to the next server in user-chosen priority order.
actor AnalysisServerResolver {
    static let shared = AnalysisServerResolver()

    private struct Cached {
        let coordinator: AnalysisCoordinator
        let resolvedAt: Date
    }

    private var cached: Cached?
    private var inFlight: Task<AnalysisCoordinator?, Never>?
    private static let cacheTTL: TimeInterval = 30

    func invalidate() {
        cached = nil
    }

    func resolve(forceRefresh: Bool = false) async -> AnalysisCoordinator? {
        if !forceRefresh, let cached, Date().timeIntervalSince(cached.resolvedAt) < Self.cacheTTL {
            // Make sure the cached server is still enabled and present in the store.
            if AnalysisServerStore.enabledServers().contains(where: { $0.id == cached.coordinator.serverID }) {
                return cached.coordinator
            }
        }
        if let existing = inFlight {
            return await existing.value
        }
        let task = Task<AnalysisCoordinator?, Never> {
            await self.resolveUncached()
        }
        inFlight = task
        let result = await task.value
        inFlight = nil
        if let result {
            cached = Cached(coordinator: result, resolvedAt: Date())
        }
        return result
    }

    private func resolveUncached() async -> AnalysisCoordinator? {
        let servers = AnalysisServerStore.enabledServers()
        guard !servers.isEmpty else { return nil }
        let hasTailscale = AnalysisLocalNetworks.hasTailscaleInterface()

        for (index, server) in servers.enumerated() {
            if let (host, routeKind) = await reach(server: server, hasTailscale: hasTailscale),
               let coord = AnalysisCoordinator.make(for: server, preferredHost: host) {
                AppLogger.filmPlayer.info(
                    "Analysis server #\(index + 1, privacy: .public) reached via \(routeKind, privacy: .public)")
                Task.detached(priority: .utility) { await Self.refreshHealth(for: server, using: coord) }
                return coord
            }
            AppLogger.filmPlayer.info("Analysis server #\(index + 1, privacy: .public) unreachable; trying next")
        }
        return nil
    }

    func checkSingle(_ server: AnalysisServer) async -> (ok: Bool, route: String?, message: String) {
        let hasTailscale = AnalysisLocalNetworks.hasTailscaleInterface()
        guard let (host, routeKind) = await reach(server: server, hasTailscale: hasTailscale),
              let coord = AnalysisCoordinator.make(for: server, preferredHost: host) else {
            return (false, nil, String(localized: "Couldn't reach \(server.name) on the local network or Tailscale.", comment: "Analysis server connection test result; the argument is a server name; LAN is the local network"))
        }
        do {
            let allowed = try await coord.check()
            if allowed {
                await Self.refreshHealth(for: server, using: coord)
                cached = nil
                return (true, routeKind, String(localized: "Connected via \(routeKind) (\(host)).", comment: "Analysis server connection test result; the arguments are a route, such as LAN or Tailscale, and a host name"))
            } else {
                return (false, routeKind, String(localized: "Reached via \(routeKind), but the server refused this device. Pair it again.", comment: "Analysis server connection test result; the argument is a route, such as LAN or Tailscale"))
            }
        } catch {
            return (false, routeKind, String(localized: "Reached \(host), but the check failed: \(error.localizedDescription)", comment: "Analysis server connection test result; the arguments are a host name and an error"))
        }
    }

    /// Probes `server` across same-LAN, Tailscale, and fallback addresses in parallel;
    /// if nothing answers and the server has on-link LAN addresses with wake enabled,
    /// attempts WoL + macOS TCP-SYN wake.
    private func reach(server: AnalysisServer, hasTailscale: Bool) async -> (host: String, kind: String)? {
        let onLinkLAN = AnalysisLocalNetworks.onThisNetwork(server.lanAddresses)
        let tailscale = server.tailscaleAddresses
        let tailscaleSet = Set(tailscale)
        let onLinkSet = Set(onLinkLAN)

        var order: [String] = []
        var seen = Set<String>()
        for addr in onLinkLAN + tailscale + server.otherAddresses + server.lanAddresses {
            if !addr.isEmpty, seen.insert(addr).inserted { order.append(addr) }
        }
        let candidates = order
        guard !candidates.isEmpty, let nwPort = NWEndpoint.Port(rawValue: server.servicePort) else { return nil }

        func probeRound() async -> Set<String> {
            await withTaskGroup(of: (String, Bool).self) { group in
                for candidate in candidates {
                    let timeout: Double = tailscaleSet.contains(candidate) ? (hasTailscale ? 4.5 : 2.0) : 1.5
                    group.addTask { (candidate, await AnalysisServerWake.connects(candidate, nwPort, timeout: timeout)) }
                }
                var answered = Set<String>()
                for await (candidate, ok) in group where ok { answered.insert(candidate) }
                return answered
            }
        }

        var answered = await probeRound()
        // Just like Apparition's CompanionRoutes: if Tailscale is up and nothing answered on the
        // first round (e.g. Tailscale tunnel waking after network change), retry once.
        if answered.isEmpty, hasTailscale, !tailscale.isEmpty {
            try? await Task.sleep(for: .seconds(2))
            answered = await probeRound()
        }

        if let first = candidates.first(where: answered.contains) {
            let kind = onLinkSet.contains(first) ? "LAN" : (tailscaleSet.contains(first) ? "Tailscale" : String(localized: "saved address", comment: "How an analysis server was reached: the address saved when pairing"))
            return (first, kind)
        }

        // Nothing answered: try waking on LAN (WoL magic packet + macOS TCP-SYN knock).
        if server.wakeEnabled, !onLinkLAN.isEmpty,
           let woke = await AnalysisServerWake.wakeOnLAN(
               lanAddresses: onLinkLAN,
               macAddresses: server.macAddresses,
               servicePort: server.servicePort,
               platform: server.platform
           ) {
            return (woke, String(localized: "LAN (woken)", comment: "How an analysis server was reached: over the local network, after waking it"))
        }

        return nil
    }

    private static func refreshHealth(for server: AnalysisServer, using coordinator: AnalysisCoordinator) async {
        guard let info = try? await coordinator.health() else { return }
        AnalysisServerStore.update(id: server.id) { updated in
            if let name = info.hostName, !name.isEmpty { updated.name = name }
            if let platform = info.platform, !platform.isEmpty { updated.platform = platform }
            if let lan = info.lan, !lan.isEmpty { updated.mergeAddresses(lan, replacingLAN: true) }
            if let ts = info.tailscale { updated.mergeAddresses(ts, replacingTailscale: true) }
            if let macs = info.macs, !macs.isEmpty {
                var merged = macs
                for existing in updated.macAddresses where !merged.contains(existing) { merged.append(existing) }
                updated.macAddresses = merged
            }
        }
    }
}
