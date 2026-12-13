/*
 Hypnos - Music playback target picker & Direct Handoff ("Send to Device") menus.

 Lets the user browse their Jellyfin music library on one device (e.g. Mac) while
 playing and controlling audio on another paired Convolution instance (e.g. AVP or Servo),
 and lets any video/film player hand off directly to a paired device without prompts.
 */

import SwiftUI

/// Output device picker shown in the Music library, Now Playing, and Mini Player.
/// A thin wrapper: the AirPlay-style list is `PlaybackDevicePicker`.
struct MusicOutputPickerButton: View {
    var compact: Bool = false

    var body: some View {
        PlaybackDevicePicker(purpose: .music, compact: compact)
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

/// Output picker for video and film players: AirPlay glyph, paired and nearby Convolution devices.
/// Always shown (it used to vanish until a device was paired, leaving no way to start pairing).
struct DirectHandoffMenu: View {
    let makePayload: () -> PeerHandoffPayload?
    var onSent: (() -> Void)? = nil

    var body: some View {
        PlaybackDevicePicker(purpose: .video(makePayload: makePayload, onSent: onSent))
    }
}
