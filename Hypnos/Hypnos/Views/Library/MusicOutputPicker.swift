/*
 Hypnos - Music playback target picker & Direct Handoff ("Send to Device") menus.

 Lets the user browse their Jellyfin music library on one device (e.g. Mac) while
 playing and controlling audio on another paired Convolution instance (e.g. AVP or Servo),
 and lets any video/film player hand off directly to a paired device without prompts.
 */

import SwiftUI

/// Output device picker shown in the Music library, Now Playing, and Mini Player.
struct MusicOutputPickerButton: View {
    var compact: Bool = false
    @Bindable private var manager = PeerDeviceManager.shared
    private let music = JellyfinMusicSession.shared

    var body: some View {
        let controllable = manager.controllablePeers
        Menu {
            Button {
                manager.selectLocalMusicPlayback()
            } label: {
                if !music.isRemote {
                    Label("This Device", systemImage: "checkmark")
                } else {
                    Label("This Device", systemImage: PeerPlatform.current.symbolName)
                }
            }

            if !controllable.isEmpty {
                Divider()
                ForEach(controllable) { peer in
                    let isSelected = manager.activeMusicTargetID == peer.id
                    Button {
                        manager.selectRemoteMusicTarget(peer, handoffCurrentQueue: false)
                    } label: {
                        if isSelected {
                            Label(peer.name, systemImage: "checkmark")
                        } else {
                            Label(peer.name, systemImage: peer.platform.symbolName)
                        }
                    }
                }
            }

            if !music.isRemote, music.current != nil, !controllable.isEmpty {
                Divider()
                Section("Hand Off Current Queue") {
                    ForEach(controllable) { peer in
                        Button {
                            manager.selectRemoteMusicTarget(peer, handoffCurrentQueue: true)
                        } label: {
                            Label("Play on \(peer.name)", systemImage: "arrow.up.forward.circle")
                        }
                    }
                }
            }

            if controllable.isEmpty {
                Divider()
                Text("Pair devices in Settings → Paired Devices")
            }
        } label: {
            if compact {
                Image(systemName: music.isRemote ? (music.remoteTargetSymbol ?? "hifispeaker.fill") : "hifispeaker")
                    .foregroundStyle(music.isRemote ? Color.accentColor : .primary)
                    .accessibilityLabel(music.isRemote ? "Playing on \(music.remoteTargetName ?? "Remote Device")" : "Playback Output")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: music.isRemote ? (music.remoteTargetSymbol ?? "hifispeaker.fill") : "hifispeaker")
                    Text(music.isRemote ? (music.remoteTargetName ?? "Remote") : String(localized: "This Device", comment: "Music output picker"))
                        .lineLimit(1)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(music.isRemote ? Color.accentColor : .primary)
            }
        }
        .accessibilityLabel("Playback Device")
    }
}

/// Subtle banner shown at the top of the Music browser when controlling a remote device.
struct RemoteMusicTargetBanner: View {
    @Bindable private var manager = PeerDeviceManager.shared
    private let music = JellyfinMusicSession.shared

    var body: some View {
        if music.isRemote, let targetName = music.remoteTargetName {
            HStack(spacing: 10) {
                Image(systemName: music.remoteTargetSymbol ?? "hifispeaker.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Playing on \(targetName)")
                        .font(.subheadline.weight(.semibold))
                    if manager.isConnectingRemoteMusic {
                        Text("Connecting…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !manager.remoteMusicConnected {
                        Text("Disconnected — tap a track to reconnect")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button("Play Here") {
                    manager.selectLocalMusicPlayback()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// Direct Handoff ("Send to Device") menu for video and film players.
/// Pushes playback directly to a paired peer without additional prompts.
struct DirectHandoffMenu: View {
    let makePayload: () -> PeerHandoffPayload?
    var onSent: (() -> Void)? = nil

    @Bindable private var manager = PeerDeviceManager.shared

    var body: some View {
        let targets = manager.handoffPeers
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { peer in
                    Button {
                        guard let payload = makePayload() else { return }
                        Task {
                            let ok = await manager.sendHandoff(payload, to: peer)
                            if ok { onSent?() }
                        }
                    } label: {
                        Label("Send to \(peer.name)", systemImage: peer.platform.symbolName)
                    }
                }
            } label: {
                Label("Send to Device", systemImage: "airplayvideo")
            }
        }
    }
}
