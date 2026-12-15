/*
 Hypnos - Cross-platform peer discovery, TLS-PSK server, and persistent TLS-PSK client.

 Runs identically on macOS, visionOS, iOS, and tvOS using Network.framework + RAVECompanion.
 */

import DebugTrace
import Foundation
import Network
import RAVECompanion

// MARK: - Local Address Discovery (Cross-Platform)

enum PeerLocalAddresses {
    /// Non-loopback LAN IPv4 addresses (`en*`), excluding link-local `169.254.*`.
    static func lanIPv4() -> [String] {
        enumerateIPv4(lanOnly: true)
    }

    /// All reachable IPv4 addresses (LAN first, then Tailscale `100.64.0.0/10` and other tunnels).
    static func reachableIPv4() -> [String] {
        let lan = lanIPv4()
        let all = enumerateIPv4(lanOnly: false)
        var seen = Set(lan)
        return lan + all.filter { seen.insert($0).inserted }
    }

    private static func enumerateIPv4(lanOnly: Bool) -> [String] {
        var results: [String] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0,
                  flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0 else { continue }
            let ifName = String(cString: entry.ifa_name)
            if lanOnly && !ifName.hasPrefix("en") { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            guard !text.hasPrefix("169.254.") else { continue }
            if !results.contains(text) { results.append(text) }
        }
        return results
    }
}

// MARK: - Cross-Platform Bonjour Presence & Pairing Knock Watcher

/// Advertises this Convolution instance on `_hypnos-peer-mac._tcp` and watches
/// `_hypnos-peer-knock._tcp` for incoming pairing knocks.
@MainActor
final class PeerBonjourPresence {
    struct PairKnock: Equatable, Sendable {
        let deviceID: String
        let deviceName: String
    }

    let namespace: RAVECompanionNamespace
    let hostID: String
    let hostName: () -> String
    var apiPort: UInt16 = HypnosPeerConfig.defaultAPIPort
    var onPairKnock: ((PairKnock) -> Void)?

    private var advertiser: NWListener?
    private var knockBrowser: NWBrowser?
    private var pathMonitor: NWPathMonitor?
    private var seenPairRequests: Set<String> = []
    private let queue = DispatchQueue(label: "com.illixion.hypnos.peer.presence")

    init(namespace: RAVECompanionNamespace, hostID: String, hostName: @escaping () -> String) {
        self.namespace = namespace
        self.hostID = hostID
        self.hostName = hostName
    }

    func start() {
        startAdvertising()
        startWatchingKnocks()
        if pathMonitor == nil {
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] _ in
                Task { @MainActor [weak self] in self?.updateTXTRecord() }
            }
            monitor.start(queue: queue)
            pathMonitor = monitor
        }
    }

    func stop() {
        advertiser?.cancel()
        advertiser = nil
        knockBrowser?.cancel()
        knockBrowser = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        seenPairRequests.removeAll()
    }

    func updateTXTRecord() {
        guard let advertiser else { return }
        advertiser.service = makeService()
    }

    private func makeService() -> NWListener.Service {
        typealias Key = RAVECompanionDiscovery.Key
        var txt = NWTXTRecord()
        txt[Key.version] = RAVECompanionDiscovery.version
        txt[Key.hostID] = hostID
        txt[Key.open] = "1"
        txt[Key.pairPort] = String(namespace.defaultPairPort)
        txt["api"] = String(apiPort)
        txt["pl"] = PeerPlatform.current.rawValue
        let lan = PeerLocalAddresses.lanIPv4()
        if !lan.isEmpty {
            txt[Key.addresses] = lan.joined(separator: ",")
        }
        return NWListener.Service(
            name: hostName(),
            type: namespace.hostServiceType,
            txtRecord: txt
        )
    }

    private func startAdvertising() {
        guard advertiser == nil else { return }
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = makeService()
            listener.newConnectionHandler = { connection in
                // Advertisement-only record; real traffic goes to PeerAPIServer or RAVEDirectPairingListener.
                connection.cancel()
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state {
                    AppLogger.app.error("Peer Bonjour advertisement failed: \(error.localizedDescription)")
                }
            }
            listener.start(queue: queue)
            advertiser = listener
        } catch {
            AppLogger.app.error("Could not start peer Bonjour advertisement: \(error.localizedDescription)")
        }
    }

    private func startWatchingKnocks() {
        guard knockBrowser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: namespace.knockServiceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in self?.handleKnocks(results) }
        }
        browser.start(queue: .main)
        knockBrowser = browser
    }

    private func handleKnocks(_ results: Set<NWBrowser.Result>) {
        typealias Key = RAVECompanionDiscovery.Key
        var activePairIDs = Set<String>()
        for result in results {
            guard case .bonjour(let txt) = result.metadata,
                  txt[Key.hostID] == hostID,
                  txt[Key.pairRequest] == "1",
                  let deviceID = txt[Key.deviceID], !deviceID.isEmpty else { continue }
            activePairIDs.insert(deviceID)
            if seenPairRequests.insert(deviceID).inserted {
                let name = txt[Key.name] ?? "Convolution"
                onPairKnock?(PairKnock(deviceID: deviceID, deviceName: name))
            }
        }
        seenPairRequests = seenPairRequests.intersection(activePairIDs)
    }
}

// MARK: - Authenticated TLS-PSK Server

/// Listens on `HypnosPeerConfig.defaultAPIPort` with TLS 1.2-PSK for paired peers,
/// verifies `RAVECompanionIdentify` on each connection, dispatches requests, and
/// pushes live music snapshots to subscribed controllers.
final class PeerAPIServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (
        _ peerID: String,
        _ grants: Set<PeerGrant>,
        _ request: PeerRequest,
        _ connectionID: UUID
    ) async -> PeerResponse

    private let store: PeerDeviceStore
    private let queue = DispatchQueue(label: "com.illixion.hypnos.peer.server")
    private let portListener: RAVECompanionPortListener
    private let port: UInt16
    private let requestHandler: RequestHandler

    private let lock = NSLock()
    private var connections: [UUID: ServerConnection] = [:]
    private var musicSubscribers: Set<UUID> = []
    private var started = false

    init(store: PeerDeviceStore = .shared, port: UInt16 = HypnosPeerConfig.defaultAPIPort, requestHandler: @escaping RequestHandler) {
        self.store = store
        self.port = port
        self.requestHandler = requestHandler
        self.portListener = RAVECompanionPortListener(name: "HypnosPeerAPI", queue: queue, log: AppLogger.app)
    }

    func start() {
        queue.async { [self] in
            guard !started else { return }
            started = true
            startOrReloadListener()
        }
    }

    /// Rebuilds the TLS-PSK listener whenever the keyring changes (peer added, removed, or token rotated).
    func reloadKeys() {
        queue.async { [self] in
            guard started else { return }
            startOrReloadListener()
        }
    }

    func stop() {
        queue.async { [self] in
            started = false
            listening = false
            portListener.stop()
            let active = lock.withLock { () -> [ServerConnection] in
                defer {
                    connections.removeAll()
                    musicSubscribers.removeAll()
                }
                return Array(connections.values)
            }
            for conn in active { conn.cancel() }
        }
    }

    func setMusicSubscribed(_ subscribed: Bool, connectionID: UUID) {
        lock.withLock {
            if subscribed { musicSubscribers.insert(connectionID) }
            else { musicSubscribers.remove(connectionID) }
        }
    }

    /// Pushes a live music snapshot to all subscribed remote controllers.
    func broadcastMusicSnapshot(_ snapshot: PeerMusicSnapshot) {
        let targets: [ServerConnection] = lock.withLock {
            musicSubscribers.compactMap { connections[$0] }
        }
        guard !targets.isEmpty else { return }
        guard let frame = try? PeerWireFraming.encode(PeerWireMessage.push(.musicState(snapshot))) else { return }
        for conn in targets {
            conn.sendRaw(frame)
        }
    }

    /// Disconnects any active sessions for a peer whose grants were revoked or that was unpaired.
    func disconnect(peerID: String) {
        let doomed: [ServerConnection] = lock.withLock {
            connections.values.filter { $0.authenticatedPeerID == peerID }
        }
        for conn in doomed { conn.cancel() }
    }

    /// Whether `portListener` has been started (and not stopped since): a reload then has to
    /// `replace()` it, because `start` leaves a bound listener, and the keys it holds, as they are.
    private var listening = false

    private func startOrReloadListener() {
        let credentials = store.keyring.credentials
        guard !credentials.isEmpty else {
            portListener.stop()
            listening = false
            return
        }
        if listening {
            // A listener holds its PSKs for life. `start` on a bound one did nothing, so a device paired
            // (or paired again) while another was already paired was refused with "bad MAC" until the
            // app restarted (peer harness, 2026-12-15).
            portListener.replace()
            return
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let factory: RAVECompanionPortListener.Factory = { [weak self] in
            let creds = self?.store.keyring.credentials ?? []
            let params = HypnosPeerConfig.channel.tcpParameters(credentials: creds)
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            return listener
        }
        if !started { return }
        portListener.start(factory)
        listening = true
    }

    private func accept(_ nwConnection: NWConnection) {
        let id = UUID()
        let session = ServerConnection(
            id: id,
            connection: nwConnection,
            queue: queue,
            store: store,
            requestHandler: requestHandler,
            onClose: { [weak self] closedID in
                self?.lock.withLock {
                    self?.connections.removeValue(forKey: closedID)
                    self?.musicSubscribers.remove(closedID)
                }
            }
        )
        lock.withLock { connections[id] = session }
        session.start()
    }

    private final class ServerConnection: @unchecked Sendable {
        let id: UUID
        private let connection: NWConnection
        private let queue: DispatchQueue
        private let store: PeerDeviceStore
        private let requestHandler: RequestHandler
        private let onClose: @Sendable (UUID) -> Void

        private let stateLock = NSLock()
        private var buffer = Data()
        private var closed = false
        private(set) var authenticatedPeerID: String?
        private var grants: Set<PeerGrant> = []

        init(
            id: UUID,
            connection: NWConnection,
            queue: DispatchQueue,
            store: PeerDeviceStore,
            requestHandler: @escaping RequestHandler,
            onClose: @escaping @Sendable (UUID) -> Void
        ) {
            self.id = id
            self.connection = connection
            self.queue = queue
            self.store = store
            self.requestHandler = requestHandler
            self.onClose = onClose
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.receiveNext()
                case .failed, .cancelled:
                    self?.finish()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        func sendRaw(_ data: Data) {
            connection.send(content: data, completion: .contentProcessed { _ in })
        }

        func cancel() {
            finish()
        }

        private func receiveNext() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data, !data.isEmpty {
                    let overflow = self.stateLock.withLock { () -> Bool in
                        guard data.count <= PeerWireFraming.maxFrameBytes - self.buffer.count else { return true }
                        self.buffer.append(data)
                        return false
                    }
                    if overflow {
                        self.finish()
                        return
                    }
                    self.drainFrames()
                }
                if isComplete || error != nil {
                    self.finish()
                } else if !self.isClosed {
                    self.receiveNext()
                }
            }
        }

        private var isClosed: Bool {
            stateLock.withLock { closed }
        }

        private func drainFrames() {
            while !isClosed {
                let frame: Data?
                do {
                    frame = try stateLock.withLock { try PeerWireFraming.takeFrame(from: &buffer) }
                } catch {
                    finish()
                    return
                }
                guard let frame else { return }
                handleFrame(frame)
            }
        }

        private func handleFrame(_ frame: Data) {
            // Frame 1 must be RAVECompanionIdentify bound to this TLS session.
            if authenticatedPeerID == nil {
                guard let identify = RAVECompanionIdentify.decode(frame),
                      let binding = RAVECompanionIdentify.binding(connection, exporterLabel: HypnosPeerConfig.exporterLabel),
                      let entry = store.keyring.verify(identify, binding: binding),
                      let peerID = entry.credential.deviceID else {
                    AppLogger.app.warning("Peer connection rejected: invalid identity proof")
                    finish()
                    return
                }
                stateLock.withLock {
                    authenticatedPeerID = peerID
                    grants = entry.grants
                }
                return
            }

            guard let message = try? JSONDecoder().decode(PeerWireMessage.self, from: frame) else {
                finish()
                return
            }
            guard case .request(let reqID, let body) = message,
                  let peerID = authenticatedPeerID else { return }

            // Re-read current grants from the keyring so revocations take effect immediately.
            let currentGrants = store.keyring.entry(deviceID: peerID)?.grants ?? []
            let connID = self.id
            let handler = self.requestHandler
            Task { [weak self] in
                let response = await handler(peerID, currentGrants, body, connID)
                guard let self, !self.isClosed,
                      let encoded = try? PeerWireFraming.encode(PeerWireMessage.response(id: reqID, body: response)) else { return }
                self.sendRaw(encoded)
            }
        }

        private func finish() {
            let shouldClose = stateLock.withLock { () -> Bool in
                if closed { return false }
                closed = true
                return true
            }
            guard shouldClose else { return }
            connection.cancel()
            onClose(id)
        }
    }
}

// MARK: - Authenticated TLS-PSK Client Session

/// A TLS 1.2-PSK client connection to a single paired peer.
/// Supports both request/response RPCs and live pushed events (`PeerPushEvent`).
actor PeerClientSession {
    enum ClientError: Error, LocalizedError, Sendable {
        case noAddresses
        case unreachable
        case disconnected
        case timedOut
        case protocolError(String)
        case remoteError(code: String, message: String)

        var errorDescription: String? {
            switch self {
            case .noAddresses: String(localized: "No network address saved for this device.", comment: "Peer client error")
            case .unreachable: String(localized: "Couldn't reach the device.", comment: "Peer client error")
            case .disconnected: String(localized: "Connection to device closed.", comment: "Peer client error")
            case .timedOut: String(localized: "Device didn't respond in time.", comment: "Peer client error")
            case .protocolError(let msg): msg
            case .remoteError(_, let msg): msg
            }
        }
    }

    let peerID: String
    private let addresses: [String]
    private let port: UInt16
    private let credential: RAVECompanionCredential
    private var onPush: (@Sendable (PeerPushEvent) -> Void)?
    private var onDisconnect: (@Sendable () -> Void)?

    private var connection: NWConnection?
    private var buffer = Data()
    private var pending: [String: CheckedContinuation<PeerResponse, Error>] = [:]
    private let queue = DispatchQueue(label: "com.illixion.hypnos.peer.client")

    init(
        peerID: String,
        addresses: [String],
        port: UInt16,
        credential: RAVECompanionCredential,
        onPush: (@Sendable (PeerPushEvent) -> Void)? = nil,
        onDisconnect: (@Sendable () -> Void)? = nil
    ) {
        self.peerID = peerID
        self.addresses = addresses
        self.port = port
        self.credential = credential
        self.onPush = onPush
        self.onDisconnect = onDisconnect
    }

    func connect(timeout: Duration = .seconds(5)) async throws {
        if connection != nil { return }
        guard !addresses.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw ClientError.noAddresses
        }
        let params = HypnosPeerConfig.channel.tcpParameters(credentials: [credential], connectionTimeout: 4)
        for address in addresses {
            let conn = NWConnection(host: NWEndpoint.Host(address), port: nwPort, using: params)
            do {
                try await openConnection(conn, timeout: timeout)
                guard let identify = RAVECompanionIdentify.make(
                    HypnosPeerConfig.namespace,
                    credential: credential,
                    exporterLabel: HypnosPeerConfig.exporterLabel,
                    connection: conn
                ),
                let identifyFrame = try? PeerWireFraming.encode(identify) else {
                    conn.cancel()
                    continue
                }
                try await sendRaw(identifyFrame, on: conn)
                self.connection = conn
                installLifecycle(conn)
                startReceiveLoop(conn)
                return
            } catch {
                conn.cancel()
            }
        }
        throw ClientError.unreachable
    }

    func send(_ request: PeerRequest, timeout: Duration = .seconds(8)) async throws -> PeerResponse {
        if connection == nil {
            try await connect()
        }
        guard let conn = connection else { throw ClientError.disconnected }
        let reqID = UUID().uuidString
        let frame = try PeerWireFraming.encode(PeerWireMessage.request(id: reqID, body: request))

        return try await withCheckedThrowingContinuation { continuation in
            pending[reqID] = continuation
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.failPending(id: reqID, error: ClientError.timedOut)
            }
            conn.send(content: frame, completion: .contentProcessed { [weak self] error in
                if let error {
                    timeoutTask.cancel()
                    Task { await self?.failPending(id: reqID, error: error) }
                }
            })
        }
    }

    func close() {
        let conn = connection
        connection = nil
        conn?.cancel()
        failAllPending(ClientError.disconnected)
    }

    private func openConnection(_ conn: NWConnection, timeout: Duration) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let doneLock = NSLock()
            nonisolated(unsafe) var resumed = false
            let finish: @Sendable (Result<Void, Error>) -> Void = { result in
                let first = doneLock.withLock { () -> Bool in
                    if resumed { return false }
                    resumed = true
                    return true
                }
                guard first else { return }
                continuation.resume(with: result)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let error):
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(ClientError.disconnected))
                default:
                    break
                }
            }
            conn.start(queue: queue)
            Task {
                try? await Task.sleep(for: timeout)
                finish(.failure(ClientError.timedOut))
            }
        }
    }

    private func sendRaw(_ data: Data, on conn: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private func installLifecycle(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { await self?.handleDisconnect(conn) }
            default:
                break
            }
        }
    }

    private func startReceiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task {
                guard let self else { return }
                if let data, !data.isEmpty {
                    await self.appendData(data, from: conn)
                }
                if isComplete || error != nil {
                    await self.handleDisconnect(conn)
                } else {
                    await self.continueReceiving(conn)
                }
            }
        }
    }

    private func continueReceiving(_ conn: NWConnection) {
        guard connection === conn else { return }
        startReceiveLoop(conn)
    }

    private func appendData(_ data: Data, from conn: NWConnection) {
        guard connection === conn else { return }
        guard data.count <= PeerWireFraming.maxFrameBytes - buffer.count else {
            handleDisconnect(conn)
            return
        }
        buffer.append(data)
        while true {
            let frame: Data?
            do {
                frame = try PeerWireFraming.takeFrame(from: &buffer)
            } catch {
                handleDisconnect(conn)
                return
            }
            guard let frame else { break }
            guard let message = try? JSONDecoder().decode(PeerWireMessage.self, from: frame) else { continue }
            switch message {
            case .response(let reqID, let response):
                if let cont = pending.removeValue(forKey: reqID) {
                    cont.resume(returning: response)
                }
            case .push(let event):
                onPush?(event)
            case .request:
                break
            }
        }
    }

    private func failPending(id: String, error: Error) {
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(throwing: error)
        }
    }

    private func failAllPending(_ error: Error) {
        let list = pending.values
        pending.removeAll()
        for cont in list { cont.resume(throwing: error) }
    }

    private func handleDisconnect(_ conn: NWConnection) {
        guard connection === conn else { return }
        connection = nil
        conn.cancel()
        failAllPending(ClientError.disconnected)
        onDisconnect?()
    }
}
