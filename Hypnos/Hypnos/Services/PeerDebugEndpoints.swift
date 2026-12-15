/*
 Hypnos - paired devices, Now Playing and remote control on the debug server

 What `scripts/peer-remote-harness.sh` drives with two app instances on one Mac
 (a tvOS and an iOS simulator): trust each other, send what plays, control it
 from the other side, read back both sides' players and the system Now Playing.

 Nothing personal comes back: titles are reported by length, devices by
 platform and a short id prefix, no addresses or tokens.
 */

import DebugTrace
import Foundation
import MediaPlayer

@MainActor
enum PeerDebugEndpoints {
    private static var registered = false

    struct VideoState: Encodable {
        var titleLength: Int
        var position: Double
        var duration: Double
        var isPaused: Bool
    }

    struct PeerState: Encodable {
        var id: String
        var platform: String
        var canControl: Bool
        var video: VideoState?
        var musicPlaying: Bool?
        var handoffKind: String?
    }

    struct Reply: Encodable {
        var deviceID: String
        var apiPort: Int
        var localPlayers: [VideoState]
        var current: VideoState?
        var music: MusicState
        var peers: [PeerState]
        var nowPlaying: NowPlayingState
        var transportBar: [String: Int]
        var lastAction: String?
    }

    struct MusicState: Encodable {
        var hasSong: Bool
        var isPlaying: Bool
        var isRemote: Bool
        var currentTime: Double
        /// Whether this device's own music plays (while controlling another device too).
        var localPlaying: Bool
    }

    struct NowPlayingState: Encodable {
        var hasInfo: Bool
        var titleLength: Int
        var elapsed: Double?
        var duration: Double?
        var rate: Double?
    }

    static func register() {
        guard !registered else { return }
        registered = true
        var endpoints: [DebugEndpoint] = [
            .query("peerState", "Paired devices and Now Playing: this device's id and peer port, its players "
                   + "(LocalPlaybackRegistry; titles by length), the music session (playing, controlling another "
                   + "device, its clock), each paired device's last status, the system Now Playing info, and how "
                   + "often the Apple TV transport bar was refreshed and actually rebuilt.") { _ in
                reply()
            },
            .command("peerRefresh", "Asks every paired device for its status now, then returns peerState.") { _ in
                await PeerDeviceManager.shared.refreshPeerStatuses()
                return reply()
            },
            .command("peerSend", "Moves what plays here to a paired device (the output picker's path): pause, send "
                     + "at the paused playhead, close here once it arrived.",
                     parameters: [.string("peer", "the paired device's id, or a prefix of it", required: true)]) { args in
                guard let peer = peer(args.string("peer")), let entry = LocalPlaybackRegistry.shared.current else {
                    return ["result": "no peer or nothing playing"]
                }
                let id = entry.id
                let registry = LocalPlaybackRegistry.shared
                let ok = await PeerDeviceManager.shared.transfer(PeerVideoTransfer(
                    makePayload: { registry.entries[id]?.handoffPayload },
                    pause: {
                        guard let entry = registry.entries[id], !entry.isPaused else { return false }
                        entry.controls.pause()
                        return true
                    },
                    resume: { registry.entries[id]?.controls.play() },
                    stop: { registry.handOff(id) }
                ), to: peer)
                return ["result": ok ? "delivered" : "failed"]
            },
            .command("peerVideo", "Sends a transport command to the video playing on a paired device and returns "
                     + "its status: play, pause, toggle, seek (seconds), skip (seconds, back when negative), stop.",
                     parameters: [
                        .string("peer", "the paired device's id, or a prefix of it", required: true),
                        .string("command", "the command", required: true,
                                choices: ["play", "pause", "toggle", "seek", "skip", "stop"]),
                        .number("seconds", "for seek and skip"),
                     ]) { args in
                guard let peer = peer(args.string("peer")) else { return reply() }
                let seconds = args.double("seconds") ?? 0
                let command: PeerVideoCommand = switch args.string("command") {
                case "play": .play
                case "pause": .pause
                case "seek": .seek(seconds: seconds)
                case "skip": .skip(seconds: seconds)
                case "stop": .stop
                default: .toggle
                }
                _ = await PeerDeviceManager.shared.sendVideoCommand(command, to: peer)
                return reply()
            },
            .command("peerMusicTarget", "Chooses where music plays: a paired device's id (this device then controls "
                     + "it, as the output picker's row does) or `local`.",
                     parameters: [.string("peer", "a paired device's id or prefix, or local", required: true)]) { args in
                if args.string("peer") == "local" {
                    PeerDeviceManager.shared.selectLocalMusicPlayback()
                } else if let peer = peer(args.string("peer")) {
                    PeerDeviceManager.shared.selectRemoteMusicTarget(peer)
                    try? await Task.sleep(for: .seconds(1))
                }
                return reply()
            },
        ]
        #if DEBUG
        endpoints.append(.command(
            "peerSeed", "DEBUG builds: trusts a device without the six-digit pairing (both directions, handoff and "
            + "control), for the harness. The tokens are the harness's own throwaway ones.",
            parameters: [
                .string("id", "the other device's peer id", required: true),
                .string("name", "its name", required: true),
                .string("platform", "iOS, tvOS, macOS or visionOS", required: true),
                .integer("port", "its peer port", required: true),
                .string("address", "its address", default: "127.0.0.1"),
                .string("inToken", "what it presents to this device", required: true),
                .string("outToken", "what this device presents to it", required: true),
            ]) { args in
                PeerDeviceManager.shared.seedPeerForTesting(
                    id: args.string("id") ?? "", name: args.string("name") ?? "",
                    platform: PeerPlatform(rawValue: args.string("platform") ?? "") ?? .unknown,
                    port: UInt16(clamping: Int(args.double("port") ?? 0)),
                    address: args.string("address") ?? "127.0.0.1",
                    inboundToken: args.string("inToken") ?? "", outboundToken: args.string("outToken") ?? "")
                return reply()
            })
        #endif
        DebugSurface.shared.register(endpoints)
    }

    private static func peer(_ prefix: String?) -> PairedPeer? {
        guard let prefix, !prefix.isEmpty else { return nil }
        return PeerDeviceManager.shared.peers.first { $0.id.hasPrefix(prefix) }
    }

    private static func state(_ snapshot: PeerVideoSnapshot) -> VideoState {
        VideoState(titleLength: snapshot.title.count, position: (snapshot.position() * 10).rounded() / 10,
                   duration: snapshot.durationSeconds, isPaused: snapshot.isPaused)
    }

    static func reply() -> Reply {
        let manager = PeerDeviceManager.shared
        let registry = LocalPlaybackRegistry.shared
        let music = JellyfinMusicSession.shared
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo
        var bar: [String: Int] = [:]
        #if os(tvOS)
        bar = ["refreshes": TVTransportBarStats.refreshes, "rebuilds": TVTransportBarStats.rebuilds]
        #endif
        return Reply(
            deviceID: manager.localDeviceID,
            apiPort: Int(HypnosPeerConfig.apiPort),
            localPlayers: registry.entries.values.map { state($0.snapshot) },
            current: registry.current.map { state($0.snapshot) },
            music: MusicState(hasSong: music.current != nil, isPlaying: music.isPlaying, isRemote: music.isRemote,
                              currentTime: (music.currentTime * 10).rounded() / 10,
                              localPlaying: music.localSnapshot().isPlaying),
            peers: manager.peers.map { peer in
                let status = manager.peerStatuses.first { $0.peerID == peer.id }
                return PeerState(id: String(peer.id.prefix(8)), platform: peer.platform.rawValue,
                                 canControl: peer.canControlRemote, video: status?.video.map(state),
                                 musicPlaying: status?.music?.isPlaying, handoffKind: status?.activeHandoff?.kindName)
            },
            nowPlaying: NowPlayingState(
                hasInfo: info != nil,
                titleLength: (info?[MPMediaItemPropertyTitle] as? String)?.count ?? 0,
                elapsed: info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double,
                duration: info?[MPMediaItemPropertyPlaybackDuration] as? Double,
                rate: info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double),
            transportBar: bar,
            lastAction: manager.lastActionMessage
        )
    }
}
