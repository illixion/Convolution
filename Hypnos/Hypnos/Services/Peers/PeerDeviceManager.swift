/*
 Hypnos - Central coordinator for paired devices, mutual trust, remote music control, and stateless handoff.

 Replaces `ServerHandoff` (and the Jellyfin plugin's Handoff backend) with direct peer-to-peer
 TLS-PSK communication between paired Convolution instances.
 */

import DebugTrace
import Foundation
import Network
import Observation
import RAVECompanion
#if canImport(UIKit)
import UIKit
#endif

/// An incoming pairing request awaiting the user's six-digit confirmation on this device.
@MainActor
@Observable
final class IncomingPairingApproval: Identifiable {
    let id = UUID()
    let code: String
    let deviceName: String
    let requested: Set<PeerGrant>
    /// Whether this device grants remote control privileges to the requesting device.
    var allowControl: Bool
    private let resolve: (RAVEPairingServer<PeerGrant>.Decision) -> Void
    private var resolved = false

    init(
        code: String,
        deviceName: String,
        requested: Set<PeerGrant>,
        resolve: @escaping (RAVEPairingServer<PeerGrant>.Decision) -> Void
    ) {
        self.code = code
        self.deviceName = deviceName
        self.requested = requested
        self.allowControl = requested.contains(.control)
        self.resolve = resolve
    }

    func approve() {
        guard !resolved else { return }
        resolved = true
        var grants: Set<PeerGrant> = [.handoff]
        if allowControl { grants.insert(.control) }
        resolve(.pair(grants))
    }

    func decline() {
        guard !resolved else { return }
        resolved = true
        resolve(.decline)
    }

    func abandon() {
        guard !resolved else { return }
        resolved = true
        resolve(.abandon)
    }
}

/// Active outgoing pairing attempt initiated from this device.
@MainActor
@Observable
final class OutgoingPairingSession: Identifiable {
    let id = UUID()
    let targetName: String
    /// Chosen by the user on the origin device: whether the target device should also receive
    /// remote control privileges over *this* device once mutual trust is established.
    let allowReverseControl: Bool
    let client: RAVEPairingClient<PeerGrant>
    var statusMessage: String?
    var didReciprocate = false
    var completedPeer: PairedPeer?

    init(targetName: String, allowReverseControl: Bool, client: RAVEPairingClient<PeerGrant>) {
        self.targetName = targetName
        self.allowReverseControl = allowReverseControl
        self.client = client
    }
}

/// Moving what a player plays to a paired device (`PeerDeviceManager.transfer`).
struct PeerVideoTransfer {
    /// Read after `pause`, so the receiver starts at the exact frame this player stopped on.
    var makePayload: @MainActor () -> PeerHandoffPayload?
    /// Pauses this player; true if it was playing.
    var pause: @MainActor () -> Bool
    /// Plays on here: the device couldn't take it.
    var resume: @MainActor () -> Void
    /// Closes this player once the device has it.
    var stop: @MainActor () -> Void
}

extension Notification.Name {
    /// Posted with a peer id after playback moved to that device: the Now Playing screen shows it.
    static let peerNowPlayingRequested = Notification.Name("Hypnos.PeerNowPlayingRequested")
}

struct AccountSyncFailure: Error, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

@MainActor
@Observable
final class PeerDeviceManager {
    static let shared = PeerDeviceManager()

    /// All paired Convolution devices.
    private(set) var peers: [PairedPeer] = []
    /// Live playback statuses queried on demand from paired peers (for "Continue on This Device").
    private(set) var peerStatuses: [PeerPlaybackStatus] = []
    /// Nearby unpaired or paired Convolution instances discovered via Bonjour.
    let locator: RAVECompanionLocator
    /// Incoming pairing approval prompt (presented at the app root).
    var pendingApproval: IncomingPairingApproval?
    /// Outgoing pairing flow currently in progress (if any).
    var outgoingPairing: OutgoingPairingSession?
    /// Human-readable banner/error message for the last handoff or remote control action.
    var lastActionMessage: String?

    /// Remote music control target currently selected (nil = play on this device).
    private(set) var activeMusicTargetID: String?
    private(set) var isConnectingRemoteMusic = false
    private(set) var remoteMusicConnected = false

    @ObservationIgnored private let store = PeerDeviceStore.shared
    @ObservationIgnored private var presence: PeerBonjourPresence?
    @ObservationIgnored private var directPairing: RAVEDirectPairingListener?
    @ObservationIgnored private var apiServer: PeerAPIServer?
    @ObservationIgnored private var activePairingServer: RAVEPairingServer<PeerGrant>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshingStatuses = false
    @ObservationIgnored private var remoteMusicClient: PeerClientSession?
    @ObservationIgnored private var outgoingObserverTask: Task<Void, Never>?

    static var localDeviceName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    var localDeviceID: String { store.localDeviceID }

    var activeMusicTarget: PairedPeer? {
        guard let id = activeMusicTargetID else { return nil }
        return peers.first { $0.id == id }
    }

    /// Paired peers that granted us `.control` (can be chosen as a remote music playback output).
    var controllablePeers: [PairedPeer] {
        peers.filter(\.canControlRemote)
    }

    /// Paired peers that accept direct handoff from us.
    var handoffPeers: [PairedPeer] {
        peers.filter(\.canHandoffRemote)
    }

    private init() {
        self.locator = RAVECompanionLocator(
            namespace: HypnosPeerConfig.namespace,
            deviceID: PeerDeviceStore.shared.localDeviceID,
            deviceName: { PeerDeviceManager.localDeviceName }
        )
        self.peers = store.peers()
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        peers = store.peers()

        let presence = PeerBonjourPresence(
            namespace: HypnosPeerConfig.namespace,
            hostID: localDeviceID,
            hostName: { PeerDeviceManager.localDeviceName }
        )
        presence.onPairKnock = { [weak self] knock in
            self?.handleIncomingPairKnock(knock)
        }
        presence.start()
        self.presence = presence

        let direct = RAVEDirectPairingListener(namespace: HypnosPeerConfig.namespace)
        direct.onConnection = { [weak self] connection in
            self?.handleIncomingDirectPairing(connection)
        }
        direct.setListening(true)
        self.directPairing = direct

        let server = PeerAPIServer(store: store, port: HypnosPeerConfig.apiPort) { [weak self] peerID, grants, request, connID in
            guard let self else {
                return .error(code: "unavailable", message: "Peer service stopped.")
            }
            return await self.handleIncomingRequest(peerID: peerID, grants: grants, request: request, connectionID: connID)
        }
        server.start()
        self.apiServer = server

        // Wire JellyfinMusicSession's remote control hooks.
        JellyfinMusicSession.shared.onLocalStateChanged = { [weak self] snapshot in
            self?.apiServer?.broadcastMusicSnapshot(snapshot)
        }
        JellyfinMusicSession.shared.remoteCommandSender = { [weak self] command in
            guard let self else { return }
            Task { await self.sendRemoteMusicCommand(command) }
        }

        AppLogger.app.info("PeerDeviceManager started (\(self.peers.count, privacy: .public) paired peers)")
    }

    /// Shareable link (`hypnos://pair?mac=...&name=...&port=4879&addr=...`) for pairing over Tailscale or across subnets.
    var directPairLink: URL? {
        RAVECompanionPairLink(
            HypnosPeerConfig.namespace,
            macID: localDeviceID,
            name: Self.localDeviceName,
            port: HypnosPeerConfig.namespace.defaultPairPort,
            addresses: PeerLocalAddresses.reachableIPv4()
        ).url
    }

    // MARK: - Outgoing Pairing (Origin Device)

    /// Start pairing with a nearby Convolution instance discovered over Bonjour.
    func beginPairing(nearby host: RAVECompanionLocator.NearbyHost, allowReverseControl: Bool) {
        cancelOutgoingPairing()
        let client: RAVEPairingClient<PeerGrant>
        if let pairPort = host.pairPort, !host.addresses.isEmpty {
            let link = RAVECompanionPairLink(
                HypnosPeerConfig.namespace,
                macID: host.macID,
                name: host.name,
                port: pairPort,
                addresses: host.addresses
            )
            client = RAVEPairingClient(
                locator: locator,
                link: link,
                deviceName: Self.localDeviceName,
                requested: [.handoff, .control]
            )
        } else {
            client = RAVEPairingClient(
                locator: locator,
                host: host,
                deviceName: Self.localDeviceName,
                requested: [.handoff, .control]
            )
        }
        startOutgoingClient(client, targetName: host.name, allowReverseControl: allowReverseControl)
    }

    /// Start pairing with a Convolution instance by IP/hostname (e.g. Servo's Tailscale IP) or `hypnos://pair?...` link.
    func beginPairing(addressText: String, allowReverseControl: Bool) -> Bool {
        guard let link = Self.pairLink(from: addressText) else { return false }
        cancelOutgoingPairing()
        let client = RAVEPairingClient<PeerGrant>(
            locator: locator,
            link: link,
            deviceName: Self.localDeviceName,
            requested: [.handoff, .control]
        )
        let name = link.name.isEmpty ? (link.addresses.first ?? "Device") : link.name
        startOutgoingClient(client, targetName: name, allowReverseControl: allowReverseControl)
        return true
    }

    func beginPairing(link: RAVECompanionPairLink, allowReverseControl: Bool) {
        cancelOutgoingPairing()
        let client = RAVEPairingClient<PeerGrant>(
            locator: locator,
            link: link,
            deviceName: Self.localDeviceName,
            requested: [.handoff, .control]
        )
        let name = link.name.isEmpty ? (link.addresses.first ?? "Device") : link.name
        startOutgoingClient(client, targetName: name, allowReverseControl: allowReverseControl)
    }

    func cancelOutgoingPairing() {
        outgoingObserverTask?.cancel()
        outgoingObserverTask = nil
        outgoingPairing?.client.cancel()
        outgoingPairing = nil
    }

    private func startOutgoingClient(_ client: RAVEPairingClient<PeerGrant>, targetName: String, allowReverseControl: Bool) {
        let session = OutgoingPairingSession(targetName: targetName, allowReverseControl: allowReverseControl, client: client)
        outgoingPairing = session
        client.start()
        outgoingObserverTask = Task { [weak self, weak session] in
            while !Task.isCancelled {
                guard let self, let session else { return }
                switch session.client.state {
                case .paired(let grant):
                    await self.completeOutgoingPairing(session: session, grant: grant)
                    return
                case .failed, .idle:
                    return
                case .waitingForHost, .confirming:
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
    }

    /// Saves the paired target, mints a reverse token with the origin's chosen privileges,
    /// and immediately reciprocates over the newly paired TLS-PSK channel so both devices trust each other.
    private func completeOutgoingPairing(session: OutgoingPairingSession, grant: RAVEPairingGrant) async {
        let peerID = grant.macID.isEmpty ? UUID().uuidString : grant.macID
        let outboundGrants = Set((grant.grants ?? []).compactMap(PeerGrant.init(rawValue:)))
        var inboundGrants: Set<PeerGrant> = [.handoff]
        if session.allowReverseControl { inboundGrants.insert(.control) }

        guard let inboundToken = try? RAVECompanionCredential.generateToken() else {
            session.statusMessage = String(localized: "Paired, but couldn't generate a mutual trust token.", comment: "Pairing error")
            return
        }

        var addresses = [session.client.connectedAddress].compactMap { $0 } + grant.addresses
        var seen = Set<String>()
        addresses = addresses.filter { seen.insert($0).inserted }

        let existing = store.peer(id: peerID)
        var peer = existing ?? PairedPeer(
            id: peerID,
            name: grant.macName.isEmpty ? session.targetName : grant.macName,
            platform: .unknown,
            apiPort: HypnosPeerConfig.defaultAPIPort,
            lanAddresses: [],
            tailscaleAddresses: [],
            otherAddresses: [],
            outboundGrants: outboundGrants,
            inboundGrants: inboundGrants,
            pairedAt: Date()
        )
        if !grant.macName.isEmpty { peer.name = grant.macName }
        peer.outboundGrants = outboundGrants
        peer.inboundGrants = inboundGrants
        peer.mergeAddresses(addresses)

        peers = store.upsert(peer, outboundToken: grant.token, inboundToken: inboundToken)
        apiServer?.reloadKeys()

        // Immediately send reverse trust over the authenticated TLS-PSK channel.
        let reciprocation = PeerReciprocation(
            peerID: localDeviceID,
            peerName: Self.localDeviceName,
            platform: .current,
            apiPort: HypnosPeerConfig.apiPort,
            addresses: PeerLocalAddresses.reachableIPv4(),
            token: inboundToken,
            grants: inboundGrants
        )
        let client = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: grant.token, deviceID: localDeviceID)
        )
        do {
            let reply = try await client.send(.reciprocate(reciprocation), timeout: .seconds(8))
            await client.close()
            if case .reciprocated(_, let peerName, let platform, let apiPort, let remoteAddrs) = reply {
                peers = store.update(id: peer.id) { updated in
                    if !peerName.isEmpty { updated.name = peerName }
                    updated.platform = platform
                    updated.apiPort = apiPort
                    updated.mergeAddresses(remoteAddrs)
                }
                session.didReciprocate = true
                session.completedPeer = store.peer(id: peer.id)
                session.statusMessage = String(localized: "Paired mutually with \(peer.name).", comment: "Pairing success")
            } else {
                session.completedPeer = peer
                session.statusMessage = String(localized: "Paired with \(peer.name).", comment: "Pairing success")
            }
        } catch {
            await client.close()
            session.completedPeer = peer
            session.statusMessage = String(localized: "Paired with \(peer.name) (reverse trust will sync on next connect).", comment: "Pairing partial success")
            AppLogger.app.warning("Reciprocation after pairing failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Incoming Pairing (Target Device)

    private func handleIncomingPairKnock(_ knock: PeerBonjourPresence.PairKnock) {
        guard activePairingServer == nil, knock.deviceID != localDeviceID else { return }
        let server = makePairingServer(deviceID: knock.deviceID, deviceName: knock.deviceName)
        activePairingServer = server
        do {
            try server.start()
        } catch {
            activePairingServer = nil
            AppLogger.app.error("Failed to start pairing server for knock: \(error.localizedDescription)")
        }
    }

    private func handleIncomingDirectPairing(_ connection: NWConnection) {
        guard activePairingServer == nil else {
            connection.cancel()
            return
        }
        let server = makePairingServer(deviceID: nil, deviceName: "Convolution")
        activePairingServer = server
        server.start(accepting: connection)
    }

    private func makePairingServer(deviceID: String?, deviceName: String) -> RAVEPairingServer<PeerGrant> {
        let context = RAVEPairingServer<PeerGrant>.Context(
            namespace: HypnosPeerConfig.namespace,
            deviceID: deviceID,
            deviceName: deviceName,
            hostID: localDeviceID,
            hostName: Self.localDeviceName,
            defaultGrants: [.handoff, .control],
            addresses: { PeerLocalAddresses.reachableIPv4() },
            enroll: { [weak self] id, name, grants, _ in
                self?.enrollInboundPeer(id: id, name: name, grants: grants)
            }
        )
        let server = RAVEPairingServer<PeerGrant>(context: context)
        server.approve = { [weak self] request in
            guard let self else { return .abandon }
            return await withCheckedContinuation { continuation in
                self.pendingApproval = IncomingPairingApproval(
                    code: request.code,
                    deviceName: request.deviceName,
                    requested: request.requested
                ) { [weak self] decision in
                    self?.pendingApproval = nil
                    continuation.resume(returning: decision)
                }
            }
        }
        server.onApprovalCancelled = { [weak self] in
            self?.pendingApproval?.abandon()
            self?.pendingApproval = nil
        }
        server.onFinish = { [weak self] outcome, _ in
            self?.activePairingServer = nil
            AppLogger.app.info("Incoming pairing finished: \(String(describing: outcome), privacy: .public)")
        }
        return server
    }

    private func enrollInboundPeer(id: String, name: String, grants: Set<PeerGrant>) -> String? {
        guard let token = try? RAVECompanionCredential.generateToken() else { return nil }
        let existing = store.peer(id: id)
        var peer = existing ?? PairedPeer(
            id: id,
            name: name.isEmpty ? "Convolution" : name,
            platform: .unknown,
            apiPort: HypnosPeerConfig.defaultAPIPort,
            lanAddresses: [],
            tailscaleAddresses: [],
            otherAddresses: [],
            outboundGrants: [],
            inboundGrants: grants,
            pairedAt: Date()
        )
        if !name.isEmpty { peer.name = name }
        peer.inboundGrants = grants
        peers = store.upsert(peer, inboundToken: token)
        apiServer?.reloadKeys()
        return token
    }

    // MARK: - Managing Paired Peers

    func setInboundAccountsAllowed(_ allowed: Bool, for peerID: String) {
        peers = store.update(id: peerID) { peer in
            if allowed { peer.inboundGrants.insert(.accounts) }
            else { peer.inboundGrants.remove(.accounts) }
        }
        apiServer?.reloadKeys()
    }

    func setInboundControlAllowed(_ allowed: Bool, for peerID: String) {
        peers = store.update(id: peerID) { peer in
            if allowed { peer.inboundGrants.insert(.control) }
            else { peer.inboundGrants.remove(.control) }
        }
        if !allowed {
            // Re-check active connections; if the peer tries control commands they are now rejected.
            apiServer?.reloadKeys()
        }
    }

    func unpair(peerID: String) {
        if activeMusicTargetID == peerID {
            selectLocalMusicPlayback()
        }
        apiServer?.disconnect(peerID: peerID)
        peers = store.remove(id: peerID)
        peerStatuses.removeAll { $0.peerID == peerID }
        apiServer?.reloadKeys()
    }

    // MARK: - Incoming Authenticated Requests (Server Side)

    private func handleIncomingRequest(
        peerID: String,
        grants: Set<PeerGrant>,
        request: PeerRequest,
        connectionID: UUID
    ) async -> PeerResponse {
        switch request {
        case .reciprocate(let info):
            guard info.peerID == peerID else {
                return .error(code: "mismatch", message: "Peer ID does not match authenticated identity.")
            }
            let existing = store.peer(id: peerID)
            var peer = existing ?? PairedPeer(
                id: peerID,
                name: info.peerName,
                platform: info.platform,
                apiPort: info.apiPort,
                lanAddresses: [],
                tailscaleAddresses: [],
                otherAddresses: [],
                outboundGrants: info.grants,
                inboundGrants: grants,
                pairedAt: Date()
            )
            if !info.peerName.isEmpty { peer.name = info.peerName }
            peer.platform = info.platform
            peer.apiPort = info.apiPort
            peer.outboundGrants = info.grants
            peer.mergeAddresses(info.addresses)
            peers = store.upsert(peer, outboundToken: info.token)
            return .reciprocated(
                peerID: localDeviceID,
                peerName: Self.localDeviceName,
                platform: .current,
                apiPort: HypnosPeerConfig.apiPort,
                addresses: PeerLocalAddresses.reachableIPv4()
            )

        case .status:
            guard grants.contains(.handoff) || grants.contains(.control) else {
                return .error(code: "forbidden", message: "Handoff access not granted.")
            }
            return .status(currentLocalStatus())

        case .handoff(let payload):
            guard grants.contains(.handoff) || grants.contains(.control) else {
                return .error(code: "forbidden", message: "Handoff access not granted.")
            }
            receiveDirectHandoff(payload)
            return .ok

        case .subscribeMusic:
            guard grants.contains(.control) || grants.contains(.handoff) else {
                return .error(code: "forbidden", message: "Remote control not granted.")
            }
            apiServer?.setMusicSubscribed(true, connectionID: connectionID)
            return .musicSnapshot(JellyfinMusicSession.shared.localSnapshot())

        case .unsubscribeMusic:
            apiServer?.setMusicSubscribed(false, connectionID: connectionID)
            return .ok

        case .music(let command):
            guard grants.contains(.control) else {
                return .error(code: "forbidden", message: "Remote control privilege is not enabled for this device.")
            }
            // If this device was itself controlling a remote target, switch back to local playback when controlled.
            if activeMusicTargetID != nil {
                selectLocalMusicPlayback()
            }
            JellyfinMusicSession.shared.applyRemoteCommand(command)
            return .musicSnapshot(JellyfinMusicSession.shared.localSnapshot())

        case .youTubeSession:
            guard grants.contains(.accounts) else {
                return .error(code: "forbidden", message: "Account Sync isn't turned on for this device.")
            }
            #if HYPNOS_YOUTUBE
            return .youTubeSession(await YouTubeAccount.shared.exportSession())
            #else
            return .error(code: "unsupported", message: "This build has no YouTube.")
            #endif

        case .youTubeSessionForget:
            guard grants.contains(.accounts) else {
                return .error(code: "forbidden", message: "Account Sync isn't turned on for this device.")
            }
            #if HYPNOS_YOUTUBE
            await YouTubeAccount.shared.signOut()
            return .ok
            #else
            return .error(code: "unsupported", message: "This build has no YouTube.")
            #endif

        case .youTubeSessionSend(let session):
            guard grants.contains(.accounts) else {
                return .error(code: "forbidden", message: "Account Sync isn't turned on for this device.")
            }
            #if HYPNOS_YOUTUBE
            return await YouTubeAccount.shared.importSession(session)
                ? .ok : .error(code: "invalid", message: "The session held no YouTube sign-in.")
            #else
            return .error(code: "unsupported", message: "This build has no YouTube.")
            #endif

        case .video(let command):
            guard grants.contains(.control) else {
                return .error(code: "forbidden", message: "Remote control privilege is not enabled for this device.")
            }
            guard LocalPlaybackRegistry.shared.perform(command) else {
                return .error(code: "idle", message: String(localized: "Nothing is playing on \(Self.localDeviceName).", comment: "Remote control error; the argument is a device name"))
            }
            AppLogger.app.info("Peer video command \(command.logName, privacy: .public)")
            // Controls act on the next runloop turn (a seek lands later still): answer with
            // what the command asked for rather than a state that hasn't caught up.
            var status = currentLocalStatus()
            if var video = status.video {
                switch command {
                case .play: video.isPaused = false
                case .pause: video.isPaused = true
                case .toggle: video.isPaused.toggle()
                case .seek(let seconds): video.positionSeconds = max(0, seconds)
                case .skip(let seconds): video.positionSeconds = max(0, video.positionSeconds + seconds)
                case .stop: status.video = nil; status.activeHandoff = nil
                }
                if case .stop = command {} else { status.video = video }
            }
            return .status(status)
        }
    }

    // MARK: - Stateless Handoff

    private func currentLocalStatus() -> PeerPlaybackStatus {
        let local = LocalPlaybackRegistry.shared.current
        var activeHandoff = local?.handoffPayload
        let musicSnap: PeerMusicSnapshot? = JellyfinMusicSession.shared.isRemote ? nil : (
            JellyfinMusicSession.shared.current != nil ? JellyfinMusicSession.shared.localSnapshot() : nil
        )
        if activeHandoff == nil, let musicSnap, let idx = musicSnap.currentIndex {
            activeHandoff = .music(
                queue: musicSnap.queue,
                currentIndex: idx,
                positionSeconds: musicSnap.currentTime,
                isPlaying: musicSnap.isPlaying
            )
        }
        return PeerPlaybackStatus(
            peerID: localDeviceID,
            peerName: Self.localDeviceName,
            platform: .current,
            activeHandoff: activeHandoff,
            music: musicSnap,
            updatedAt: Date(),
            video: local?.snapshot
        )
    }

    /// What this device answers a paired device's `.status` with (the Now Playing screen's own row, and the harness).
    var localStatus: PeerPlaybackStatus { currentLocalStatus() }

    /// Queries all paired peers in parallel for their current stateless playback status.
    func refreshPeerStatuses() async {
        guard !refreshingStatuses else { return }
        let candidates = handoffPeers
        guard !candidates.isEmpty else {
            if !peerStatuses.isEmpty { peerStatuses = [] }
            return
        }
        refreshingStatuses = true
        defer { refreshingStatuses = false }

        let localID = localDeviceID
        var results: [PeerPlaybackStatus] = []
        await withTaskGroup(of: PeerPlaybackStatus?.self) { group in
            for peer in candidates {
                guard let token = store.outboundToken(for: peer), !token.isEmpty else { continue }
                let addrs = resolvedAddresses(for: peer)
                let port = peer.apiPort
                group.addTask {
                    let client = PeerClientSession(
                        peerID: peer.id,
                        addresses: addrs,
                        port: port,
                        credential: RAVECompanionCredential(token: token, deviceID: localID)
                    )
                    defer { Task { await client.close() } }
                    guard let reply = try? await client.send(.status, timeout: .seconds(3)),
                          case .status(let status) = reply,
                          status.activeHandoff != nil || status.video != nil else { return nil }
                    return status
                }
            }
            for await status in group {
                if let status { results.append(status) }
            }
        }
        results.sort { $0.updatedAt > $1.updatedAt }
        if results != peerStatuses {
            peerStatuses = results
        }
    }

    /// Directly pushes media playback to a paired peer without additional prompts.
    @discardableResult
    func sendHandoff(_ payload: PeerHandoffPayload, to peer: PairedPeer) async -> Bool {
        guard let token = store.outboundToken(for: peer), !token.isEmpty else {
            lastActionMessage = String(localized: "Missing pairing credentials for \(peer.name).", comment: "Handoff error")
            return false
        }
        let client = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: token, deviceID: localDeviceID)
        )
        defer { Task { await client.close() } }
        do {
            let reply = try await client.send(.handoff(payload), timeout: .seconds(5))
            switch reply {
            case .ok:
                lastActionMessage = String(localized: "Sent to \(peer.name).", comment: "Handoff success")
                return true
            case .error(_, let msg):
                lastActionMessage = msg
                return false
            default:
                return true
            }
        } catch {
            AppLogger.app.warning("Handoff send failed: \(error.logCode, privacy: .public) over \(self.resolvedAddresses(for: peer).count, privacy: .public) addresses")
            lastActionMessage = String(localized: "Couldn't reach \(peer.name).", comment: "Handoff error")
            return false
        }
    }

    /// Moves a playing title to `peer`: pause here, send it at the paused playhead, then close it here
    /// (two devices never play, or report progress for, the same title) and show the peer's Now Playing.
    /// A send that timed out may still have arrived, so the peer is asked before playing on here.
    @discardableResult
    func transfer(_ transfer: PeerVideoTransfer, to peer: PairedPeer) async -> Bool {
        let wasPlaying = transfer.pause()
        guard let payload = transfer.makePayload() else {
            if wasPlaying { transfer.resume() }
            return false
        }
        var delivered = await sendHandoff(payload, to: peer)
        if !delivered, let status = await fetchStatus(of: peer), status.activeHandoff?.sameTitle(as: payload) == true {
            delivered = true
            lastActionMessage = String(localized: "Sent to \(peer.name).", comment: "Handoff success")
        }
        AppLogger.app.info("Handoff to a paired \(peer.platform.rawValue, privacy: .public) \(delivered ? "delivered" : "failed", privacy: .public)")
        guard delivered else {
            if wasPlaying { transfer.resume() }
            return false
        }
        transfer.stop()
        // After the player has gone: a tab change made while the Apple TV's player cover was still
        // closing was dropped, and the sender stayed on the title's page.
        let peerID = peer.id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            NotificationCenter.default.post(name: .peerNowPlayingRequested, object: peerID)
        }
        return true
    }

    /// One peer's playback status, or nil when it can't be reached.
    func fetchStatus(of peer: PairedPeer) async -> PeerPlaybackStatus? {
        guard let token = store.outboundToken(for: peer), !token.isEmpty else { return nil }
        let client = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: token, deviceID: localDeviceID)
        )
        defer { Task { await client.close() } }
        guard let reply = try? await client.send(.status, timeout: .seconds(3)),
              case .status(let status) = reply else { return nil }
        return status
    }

    /// Drives the video or film playing on `peer`. Returns its status after the command, or nil
    /// (with `lastActionMessage` saying why).
    func sendVideoCommand(_ command: PeerVideoCommand, to peer: PairedPeer) async -> PeerPlaybackStatus? {
        guard peer.canControlRemote else {
            lastActionMessage = String(localized: "\(peer.name) hasn't granted remote control privileges.", comment: "Remote control error")
            return nil
        }
        guard let token = store.outboundToken(for: peer), !token.isEmpty else {
            lastActionMessage = String(localized: "Missing credentials for \(peer.name).", comment: "Remote control error")
            return nil
        }
        let client = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: token, deviceID: localDeviceID)
        )
        defer { Task { await client.close() } }
        do {
            switch try await client.send(.video(command), timeout: .seconds(5)) {
            case .status(let status):
                replacePeerStatus(status)
                return status
            case .error(_, let message):
                lastActionMessage = message
            default:
                break
            }
        } catch {
            lastActionMessage = String(localized: "Couldn't reach \(peer.name).", comment: "Remote control error")
        }
        return nil
    }

    /// Takes `peer`'s YouTube sign-in as this device's, then has `peer` forget it: one session, one owner,
    /// because Google rotates a session's tokens on each device that holds it and two copies drift apart.
    /// Returns a line for the user.
    func pullYouTubeSession(from peer: PairedPeer) async -> String {
        #if HYPNOS_YOUTUBE
        switch await accountRequest(.youTubeSession, to: peer) {
        case .success(.youTubeSession(let session?)):
            guard await YouTubeAccount.shared.importSession(session) else {
                return String(localized: "\(peer.name)'s session couldn't be used.", comment: "Account sync result")
            }
            switch await accountRequest(.youTubeSessionForget, to: peer) {
            case .success(.ok):
                return String(localized: "YouTube sign-in moved here from \(peer.name).", comment: "Account sync result")
            default:
                return String(localized: "Signed in here, but \(peer.name) couldn't be told to sign out. Sign out there so only this device holds the session.", comment: "Account sync result")
            }
        case .success(.youTubeSession(nil)):
            return String(localized: "\(peer.name) isn't signed in to YouTube.", comment: "Account sync result")
        case .success(.error(_, let message)): return message
        case .success: return String(localized: "Unexpected answer from \(peer.name).", comment: "Account sync result")
        case .failure(let failure): return failure.message
        }
        #else
        return ""
        #endif
    }

    /// Hands this device's YouTube sign-in to `peer`, which owns it from then on; once it has taken it,
    /// this device signs out locally. Returns a line for the user.
    func pushYouTubeSession(to peer: PairedPeer) async -> String {
        #if HYPNOS_YOUTUBE
        guard let session = await YouTubeAccount.shared.exportSession() else {
            return String(localized: "This device isn't signed in to YouTube.", comment: "Account sync result")
        }
        switch await accountRequest(.youTubeSessionSend(session), to: peer) {
        case .success(.ok):
            await YouTubeAccount.shared.signOut()
            return String(localized: "YouTube sign-in moved to \(peer.name).", comment: "Account sync result")
        case .success(.error(_, let message)): return message
        case .success: return String(localized: "Unexpected answer from \(peer.name).", comment: "Account sync result")
        case .failure(let failure): return failure.message
        }
        #else
        return ""
        #endif
    }

    private func accountRequest(_ request: PeerRequest, to peer: PairedPeer) async -> Result<PeerResponse, AccountSyncFailure> {
        guard let token = store.outboundToken(for: peer), !token.isEmpty else {
            return .failure(.init(String(localized: "Missing credentials for \(peer.name).", comment: "Remote control error")))
        }
        let client = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: token, deviceID: localDeviceID)
        )
        defer { Task { await client.close() } }
        do {
            return .success(try await client.send(request, timeout: .seconds(8)))
        } catch {
            return .failure(.init(String(localized: "Couldn't reach \(peer.name).", comment: "Remote control error")))
        }
    }

    /// Puts one peer's fresh status in `peerStatuses` (or takes it out when nothing plays there).
    func replacePeerStatus(_ status: PeerPlaybackStatus) {
        var statuses = peerStatuses.filter { $0.peerID != status.peerID }
        if status.activeHandoff != nil || status.video != nil { statuses.append(status) }
        statuses.sort { $0.updatedAt > $1.updatedAt }
        if statuses != peerStatuses { peerStatuses = statuses }
    }

    private func receiveDirectHandoff(_ payload: PeerHandoffPayload) {
        AppLogger.app.info("Handoff received: \(payload.kindName, privacy: .public) at \(payload.positionSeconds, format: .fixed(precision: 1), privacy: .public) s")
        switch payload {
        case .libraryItem(let id, _, let position):
            // Anything playing here gives way to what was sent.
            for entry in LocalPlaybackRegistry.shared.entries.values { entry.controls.pause() }
            LibraryHandoff.receiveDirect(itemId: id, play: true, startSeconds: position)
        case .link(let url, _, _):
            NotificationCenter.default.post(name: SceneDelegate.sharedURLNotification, object: url)
        case .music(let queue, let currentIndex, let positionSeconds, let isPlaying):
            if activeMusicTargetID != nil {
                selectLocalMusicPlayback()
            }
            JellyfinMusicSession.shared.applyRemoteCommand(
                .play(tracks: queue, startIndex: currentIndex, startPosition: positionSeconds)
            )
            if !isPlaying {
                JellyfinMusicSession.shared.pause()
            }
        }
    }

    // MARK: - Remote Music Control

    /// Switch the Music library's playback output to a paired peer (e.g. AVP or Servo).
    /// - Parameter handoffCurrentQueue: if true and local music is playing, transfers the queue & pauses locally.
    func selectRemoteMusicTarget(_ peer: PairedPeer, handoffCurrentQueue: Bool = false) {
        guard peer.canControlRemote else {
            lastActionMessage = String(localized: "\(peer.name) hasn't granted remote control privileges.", comment: "Remote music error")
            return
        }
        guard let token = store.outboundToken(for: peer), !token.isEmpty else {
            lastActionMessage = String(localized: "Missing credentials for \(peer.name).", comment: "Remote music error")
            return
        }

        let transferPayload: PeerMusicCommand?
        if handoffCurrentQueue, !JellyfinMusicSession.shared.isRemote,
           let idx = JellyfinMusicSession.shared.currentIndex, !JellyfinMusicSession.shared.queue.isEmpty {
            let pos = JellyfinMusicSession.shared.currentTime
            let queue = JellyfinMusicSession.shared.queue
            JellyfinMusicSession.shared.pause()
            transferPayload = .play(tracks: queue, startIndex: idx, startPosition: pos)
        } else {
            transferPayload = nil
        }

        disconnectRemoteMusicClient()
        activeMusicTargetID = peer.id
        isConnectingRemoteMusic = true
        remoteMusicConnected = false
        JellyfinMusicSession.shared.enterRemoteMode(targetID: peer.id, targetName: peer.name, platformSymbol: peer.platform.symbolName)

        let session = PeerClientSession(
            peerID: peer.id,
            addresses: resolvedAddresses(for: peer),
            port: peer.apiPort,
            credential: RAVECompanionCredential(token: token, deviceID: localDeviceID),
            onPush: { [weak self] event in
                if case .musicState(let snapshot) = event {
                    Task { @MainActor [weak self] in
                        guard let self, self.activeMusicTargetID == peer.id else { return }
                        JellyfinMusicSession.shared.applyRemoteSnapshot(snapshot)
                    }
                }
            },
            onDisconnect: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.activeMusicTargetID == peer.id else { return }
                    self.remoteMusicConnected = false
                    self.isConnectingRemoteMusic = false
                }
            }
        )
        remoteMusicClient = session

        Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await session.send(.subscribeMusic, timeout: .seconds(6))
                guard self.activeMusicTargetID == peer.id else { return }
                self.isConnectingRemoteMusic = false
                self.remoteMusicConnected = true
                if case .musicSnapshot(let snapshot) = reply {
                    JellyfinMusicSession.shared.applyRemoteSnapshot(snapshot)
                }
                if let transferPayload {
                    await self.sendRemoteMusicCommand(transferPayload)
                }
            } catch {
                guard self.activeMusicTargetID == peer.id else { return }
                self.isConnectingRemoteMusic = false
                self.remoteMusicConnected = false
                JellyfinMusicSession.shared.setRemoteError(
                    String(localized: "Couldn't connect to \(peer.name).", comment: "Remote music error")
                )
            }
        }
    }

    /// Return music playback to this device (leaves any remote target playing uninterrupted).
    func selectLocalMusicPlayback() {
        disconnectRemoteMusicClient()
        activeMusicTargetID = nil
        isConnectingRemoteMusic = false
        remoteMusicConnected = false
        JellyfinMusicSession.shared.exitRemoteMode()
    }

    private func disconnectRemoteMusicClient() {
        if let client = remoteMusicClient {
            remoteMusicClient = nil
            Task {
                _ = try? await client.send(.unsubscribeMusic, timeout: .seconds(1))
                await client.close()
            }
        }
    }

    private func sendRemoteMusicCommand(_ command: PeerMusicCommand) async {
        guard let target = activeMusicTarget else { return }
        if remoteMusicClient == nil {
            selectRemoteMusicTarget(target)
        }
        guard let client = remoteMusicClient else { return }
        do {
            let reply = try await client.send(.music(command), timeout: .seconds(6))
            switch reply {
            case .musicSnapshot(let snapshot):
                remoteMusicConnected = true
                JellyfinMusicSession.shared.applyRemoteSnapshot(snapshot)
            case .error(_, let message):
                JellyfinMusicSession.shared.setRemoteError(message)
            default:
                break
            }
        } catch {
            remoteMusicConnected = false
            JellyfinMusicSession.shared.setRemoteError(
                String(localized: "Lost connection to \(target.name).", comment: "Remote music error")
            )
        }
    }

    #if DEBUG
    /// Trusts a peer without the six-digit pairing, for the remote-control harness
    /// (`scripts/peer-remote-harness.sh`, two simulators on one Mac). DEBUG builds only.
    func seedPeerForTesting(id: String, name: String, platform: PeerPlatform, port: UInt16, address: String,
                            inboundToken: String, outboundToken: String) {
        let peer = PairedPeer(id: id, name: name, platform: platform, apiPort: port,
                              lanAddresses: [], tailscaleAddresses: [], otherAddresses: [address],
                              outboundGrants: [.handoff, .control], inboundGrants: [.handoff, .control],
                              pairedAt: Date())
        peers = store.upsert(peer, outboundToken: outboundToken, inboundToken: inboundToken)
        apiServer?.reloadKeys()
    }
    #endif

    // MARK: - Helpers

    /// Returns the best addresses to dial for `peer`: live Bonjour LAN addresses first, then saved LAN/Tailscale/other.
    func resolvedAddresses(for peer: PairedPeer) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        if let live = locator.nearby.first(where: { $0.macID == peer.id }) {
            for addr in live.addresses where !addr.isEmpty {
                if seen.insert(addr).inserted { result.append(addr) }
            }
        }
        for addr in peer.allAddresses where !addr.isEmpty {
            if seen.insert(addr).inserted { result.append(addr) }
        }
        return result
    }

    /// Parses either a `hypnos://pair?...` URL or a raw IP/hostname (e.g. `100.103.115.47`, `servo.local`).
    static func pairLink(from text: String) -> RAVECompanionPairLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let link = RAVECompanionPairLink(HypnosPeerConfig.namespace, url: url) {
            return link
        }
        var host = trimmed
        if let url = URL(string: trimmed), url.scheme != nil, let urlHost = url.host() { host = urlHost }
        if host.hasPrefix("[") { host = String(host.dropFirst().prefix { $0 != "]" }) }
        else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        guard !host.isEmpty, !host.contains("/"), !host.contains(" ") else { return nil }
        return RAVECompanionPairLink(HypnosPeerConfig.namespace, macID: "", name: "", addresses: [host])
    }
}
