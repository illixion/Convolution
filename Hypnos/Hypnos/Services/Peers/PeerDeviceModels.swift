/*
 Hypnos - Peer-to-peer device pairing, remote music control, and stateless handoff models

 Built on RAVESDK's `RAVECompanion` (six-digit numeric comparison pairing + TLS 1.2-PSK channels
 with per-connection `RAVECompanionIdentify` proofs). Every Convolution instance (macOS, visionOS,
 iOS, tvOS) is a symmetric peer: pairing establishes mutual trust in one flow, with each side
 independently choosing whether to grant remote control privileges to the other.
 */

import Foundation
import RAVECompanion

/// Namespace and channel schedule for Convolution peer-to-peer connections.
enum HypnosPeerConfig {
    static let namespace = RAVECompanionNamespace(
        serviceStem: "hypnos-peer",
        labelPrefix: "HypnosPeer",
        urlScheme: "hypnos",
        defaultPairPort: 4879,
        hostAppName: "Convolution"
    )
    static let channel = RAVECompanionChannel(
        identityBase: "HypnosPeer/v1",
        salt: "HypnosPeer-API-PSK-v1"
    )
    static let exporterLabel = "EXPORTER-HypnosPeer-Control-Device-v1"
    static let defaultAPIPort: UInt16 = 8479
    /// The port this instance serves paired devices on. A DEBUG build takes `hypnosPeer.apiPort` from
    /// its defaults (`-UITestDefault hypnosPeer.apiPort=8480`) so two simulators on one Mac, which
    /// share its network, can both serve (`scripts/peer-remote-harness.sh`).
    static var apiPort: UInt16 {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "hypnosPeer.apiPort"),
           let port = UInt16(raw), port > 1024 { return port }
        #endif
        return defaultAPIPort
    }
    static let deviceIDKey = "hypnosPeer.deviceID"
    static let peersStorageKey = "hypnosPeer.pairedPeers"
    static let enabledKey = "hypnosPeer.enabled"
}

/// Capabilities one paired Convolution device may grant to another.
enum PeerGrant: String, Codable, Hashable, Sendable, CaseIterable {
    /// Query what is currently playing ("Continue on This Device") and send/receive direct handoff.
    case handoff
    /// Remotely control music playback (queue, transport, volume) and initiate playback on this device.
    case control
    /// Receive a YouTube sign-in from this peer, replacing this device's. Gives full access to the
    /// account, so it is never part of pairing: each device turns it on per peer, in Paired Devices.
    case accounts

    var displayName: String {
        switch self {
        case .accounts: String(localized: "Account Sync", comment: "Peer grant name")
        case .handoff: String(localized: "Handoff", comment: "Peer grant name")
        case .control: String(localized: "Remote Control", comment: "Peer grant name")
        }
    }
}

/// Platform of a Convolution instance, used for device icons and labels.
enum PeerPlatform: String, Codable, Hashable, Sendable {
    case macOS
    case visionOS
    case iOS
    case tvOS
    case unknown

    static var current: PeerPlatform {
        #if os(macOS)
        .macOS
        #elseif os(visionOS)
        .visionOS
        #elseif os(iOS)
        .iOS
        #elseif os(tvOS)
        .tvOS
        #else
        .unknown
        #endif
    }

    var symbolName: String {
        switch self {
        case .macOS: "desktopcomputer"
        case .visionOS: "visionpro"
        case .iOS: "iphone"
        case .tvOS: "appletv"
        case .unknown: "hifispeaker"
        }
    }

    var label: String {
        switch self {
        case .macOS: "Mac"
        case .visionOS: "Vision Pro"
        case .iOS: "iPhone / iPad"
        case .tvOS: "Apple TV"
        case .unknown: "Device"
        }
    }
}

/// A paired Convolution instance stored locally.
///
/// Pairing is mutual:
/// - `outboundGrants` (and Keychain `outboundTokenAccount`) describe what *that* peer allows *us* to do.
/// - `inboundGrants` (and Keychain `inboundTokenAccount`) describe what *we* allow *that* peer to do.
struct PairedPeer: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var platform: PeerPlatform
    var apiPort: UInt16
    var lanAddresses: [String]
    var tailscaleAddresses: [String]
    var otherAddresses: [String]
    /// Grants the remote peer gave *us* (what we can do to them).
    var outboundGrants: Set<PeerGrant>
    /// Grants *we* gave the remote peer (what they can do to us).
    var inboundGrants: Set<PeerGrant>
    var pairedAt: Date

    var outboundTokenAccount: String { "hypnosPeer.\(id).out" }
    var inboundTokenAccount: String { "hypnosPeer.\(id).in" }

    var canControlRemote: Bool { outboundGrants.contains(.control) }
    var canHandoffRemote: Bool { outboundGrants.contains(.handoff) || outboundGrants.contains(.control) }
    var allowsInboundControl: Bool { inboundGrants.contains(.control) }

    var allAddresses: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for addr in lanAddresses + tailscaleAddresses + otherAddresses where !addr.isEmpty {
            if seen.insert(addr).inserted { result.append(addr) }
        }
        return result
    }

    mutating func mergeAddresses(_ raw: [String]) {
        for addr in raw.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
            if Self.isTailscale(addr) {
                if !tailscaleAddresses.contains(addr) { tailscaleAddresses.append(addr) }
            } else if Self.isIPv4(addr) {
                if !lanAddresses.contains(addr) { lanAddresses.append(addr) }
            } else {
                if !otherAddresses.contains(addr) { otherAddresses.append(addr) }
            }
        }
    }

    static func isTailscale(_ addr: String) -> Bool {
        let parts = addr.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127
    }

    static func isIPv4(_ addr: String) -> Bool {
        addr.split(separator: ".").compactMap { UInt8($0) }.count == 4
    }
}

// MARK: - Wire Protocol (Length-Prefixed JSON over TLS-PSK)

/// Framing helper: 4-byte big-endian unsigned length prefix + UTF-8 JSON payload.
enum PeerWireFraming {
    static let maxFrameBytes = 4 * 1024 * 1024

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let body = try JSONEncoder().encode(value)
        guard body.count <= maxFrameBytes else { throw FramingError.tooLarge }
        var length = UInt32(body.count).bigEndian
        var frame = Data(capacity: 4 + body.count)
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(body)
        return frame
    }

    static func takeFrame(from buffer: inout Data) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = buffer.withUnsafeBytes { raw -> UInt32 in
            let b0 = UInt32(raw[0]) << 24
            let b1 = UInt32(raw[1]) << 16
            let b2 = UInt32(raw[2]) << 8
            let b3 = UInt32(raw[3])
            return b0 | b1 | b2 | b3
        }
        guard Int(length) <= maxFrameBytes else { throw FramingError.tooLarge }
        let total = 4 + Int(length)
        guard buffer.count >= total else { return nil }
        let payload = buffer.subdata(in: 4..<total)
        buffer.removeSubrange(0..<total)
        return payload
    }

    enum FramingError: Error, Sendable {
        case tooLarge
    }
}

/// Top-level message exchanged after the initial `RAVECompanionIdentify` frame.
enum PeerWireMessage: Codable, Sendable {
    case request(id: String, body: PeerRequest)
    case response(id: String, body: PeerResponse)
    case push(PeerPushEvent)
}

/// Requests sent by a paired peer.
enum PeerRequest: Codable, Sendable {
    /// Sent immediately by the pairing initiator over the newly authenticated TLS-PSK channel
    /// so the target device automatically trusts the initiator back without a second pairing flow.
    case reciprocate(PeerReciprocation)
    /// Stateless query for what this device is currently playing (video, film, link, or music).
    case status
    /// Direct handoff: immediately open and resume media on the receiving device without a prompt.
    case handoff(PeerHandoffPayload)
    /// Execute a music playback command on this device (requires `.control` grant).
    case music(PeerMusicCommand)
    /// Subscribe this TLS-PSK connection to live `PeerMusicSnapshot` pushes.
    case subscribeMusic
    /// Unsubscribe from live music pushes.
    case unsubscribeMusic
    /// Control the video or film playing on this device (requires `.control`). Answered with `.status`.
    case video(PeerVideoCommand)
    /// Hands the sender's throwaway YouTube sign-in to this device, which owns it from then on (requires `.accounts`).
    case youTubeSessionSend(PeerAccountSession)
}

/// A web account's cookies, carried between two paired devices. Never logged.
struct PeerAccountSession: Codable, Equatable, Sendable {
    struct Cookie: Codable, Equatable, Sendable {
        var name: String
        var value: String
        var domain: String
        var path: String
        var expires: Date?
        var isSecure: Bool
        var isHTTPOnly: Bool
        var sameSite: String?
    }
    var cookies: [Cookie]
    /// The sender's web-yt-dlp backend, when it has one, so the receiver needs no typing. Secret: never logged.
    var backendEndpoint: String? = nil
    var backendToken: String? = nil
}

extension PairedPeer {
    /// Whether this device can be the one that signs in and sends: Apple TV has no browser to sign in
    /// with (its web view froze on Google's page), so it only receives. Used to hide switches that
    /// could never do anything.
    var canSendYouTubeSession: Bool { platform != .tvOS }
}

/// Transport for a video or film playing on a paired device: what its Now Playing screen sends.
enum PeerVideoCommand: Codable, Equatable, Sendable {
    case play
    case pause
    case toggle
    /// To this many seconds from the start.
    case seek(seconds: Double)
    /// By this many seconds (back when negative).
    case skip(seconds: Double)
    /// Ends playback and closes the player.
    case stop
}

/// A video or film playing on a device, as its controllers' Now Playing screens show it.
struct PeerVideoSnapshot: Codable, Equatable, Sendable {
    var title: String
    var subtitle: String?
    var positionSeconds: Double
    var durationSeconds: Double
    var isPaused: Bool
    /// When `positionSeconds` was read, on the playing device's clock.
    var sampledAt: Date

    /// Where the playhead is at `now`: the sample, moved on by the time since while playing.
    func position(at now: Date = Date()) -> Double {
        guard !isPaused else { return positionSeconds }
        let moved = positionSeconds + max(0, now.timeIntervalSince(sampledAt))
        return durationSeconds > 0 ? min(moved, durationSeconds) : moved
    }
}

enum PeerResponse: Codable, Sendable {
    case ok
    case reciprocated(peerID: String, peerName: String, platform: PeerPlatform, apiPort: UInt16, addresses: [String])
    case status(PeerPlaybackStatus)
    case musicSnapshot(PeerMusicSnapshot)
    case error(code: String, message: String)
}

enum PeerPushEvent: Codable, Sendable {
    case musicState(PeerMusicSnapshot)
}

/// Reverse-trust payload sent right after `RAVEPairingClient` completes.
struct PeerReciprocation: Codable, Equatable, Sendable {
    var peerID: String
    var peerName: String
    var platform: PeerPlatform
    var apiPort: UInt16
    var addresses: [String]
    /// Fresh 256-bit token minted by the initiator for the target to connect back.
    var token: String
    /// Grants the initiator chose to allow the target device (e.g. `[.handoff]` or `[.handoff, .control]`).
    var grants: Set<PeerGrant>
}

/// A handoff target passed directly between paired devices.
enum PeerHandoffPayload: Codable, Equatable, Sendable {
    case libraryItem(id: String, title: String, positionSeconds: Double)
    case link(url: URL, title: String, positionSeconds: Double)
    case music(queue: [JellyfinMusicItem], currentIndex: Int, positionSeconds: Double, isPlaying: Bool)

    var title: String {
        switch self {
        case .libraryItem(_, let title, _): title
        case .link(_, let title, _): title
        case .music(let queue, let idx, _, _):
            queue.indices.contains(idx) ? queue[idx].Name : String(localized: "Music", comment: "Handoff title")
        }
    }

    var positionSeconds: Double {
        switch self {
        case .libraryItem(_, _, let pos): pos
        case .link(_, _, let pos): pos
        case .music(_, _, let pos, _): pos
        }
    }

    /// A link without its `t=` start time: what identifies the title it opens.
    private static func withoutTime(_ url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        comps.queryItems = comps.queryItems?.filter { $0.name != "t" }
        return comps.url
    }

    /// For logs: the kind only, never the title or address.
    var kindName: String {
        switch self {
        case .libraryItem: "libraryItem"
        case .link: "link"
        case .music: "music"
        }
    }

    /// Whether both continue the same title (positions aside).
    func sameTitle(as other: PeerHandoffPayload) -> Bool {
        switch (self, other) {
        case (.libraryItem(let a, _, _), .libraryItem(let b, _, _)): a == b
        case (.link(let a, _, _), .link(let b, _, _)): Self.withoutTime(a) == Self.withoutTime(b)
        default: false
        }
    }
}

extension PeerVideoCommand {
    /// For logs: the command without its numbers.
    var logName: String {
        switch self {
        case .play: "play"
        case .pause: "pause"
        case .toggle: "toggle"
        case .seek: "seek"
        case .skip: "skip"
        case .stop: "stop"
        }
    }
}

/// Live stateless playback status returned by a peer on demand.
struct PeerPlaybackStatus: Codable, Equatable, Sendable {
    var peerID: String
    var peerName: String
    var platform: PeerPlatform
    var activeHandoff: PeerHandoffPayload?
    var music: PeerMusicSnapshot?
    var updatedAt: Date
    /// The video or film playing there, for a Now Playing screen. Absent from older peers.
    var video: PeerVideoSnapshot? = nil
}

