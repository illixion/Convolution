/*
 Hypnos - Now Playing: everything playing, here and on paired devices

 One screen, a tab on every platform, for what plays and where:

 - **This device**: each video or film player (`LocalPlaybackRegistry`) and the
   music session, each with its transport.
 - **Your devices**: what each paired Convolution plays (its `.status`, asked
   every two seconds while this screen shows), with play/pause, ±10 s, a
   scrubber where the platform has one, Stop, and Play Here, which moves it to
   this device. Controlling needs the Remote Control grant from that device;
   without it the row only shows what plays.

 After a title is sent to another device (`PeerDeviceManager.transfer`) the app
 switches to this tab, so the remote is right there: the Apple TV sends an
 episode to the phone, or the phone to the Apple TV, and the sender controls it.
 */

import SwiftUI

struct NowPlayingHubView: View {
    private var registry = LocalPlaybackRegistry.shared
    @Bindable private var manager = PeerDeviceManager.shared
    private let music = JellyfinMusicSession.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                section(String(localized: "On This \(PeerPlatform.current.label)", comment: "Now Playing section; the argument is a device kind")) {
                    let local = registry.entries.values.sorted { $0.activatedAt > $1.activatedAt }
                    ForEach(local) { entry in
                        NowPlayingVideoCard(
                            deviceName: PeerDeviceManager.localDeviceName,
                            symbol: PeerPlatform.current.symbolName,
                            snapshot: entry.snapshot,
                            canControl: true
                        ) { command in
                            registry.perform(command, on: entry.id)
                        }
                    }
                    if music.current != nil {
                        NowPlayingMusicCard()
                    }
                    if local.isEmpty && music.current == nil {
                        placeholder(String(localized: "Nothing is playing on this device.", comment: "Now Playing: empty"))
                    }
                }

                if !manager.peers.isEmpty {
                    section(String(localized: "Your Devices", comment: "Now Playing section: paired devices")) {
                        ForEach(manager.peers) { peer in
                            peerCard(peer)
                        }
                    }
                } else {
                    section(String(localized: "Your Devices", comment: "Now Playing section: paired devices")) {
                        placeholder(String(localized: "Pair another Convolution in Settings → Paired Devices to see and control what it plays.", comment: "Now Playing: no paired devices"))
                    }
                }

                if let message = manager.lastActionMessage {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            while !Task.isCancelled {
                await manager.refreshPeerStatuses()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder
    private func peerCard(_ peer: PairedPeer) -> some View {
        let status = manager.peerStatuses.first { $0.peerID == peer.id }
        if let video = status?.video {
            NowPlayingVideoCard(
                deviceName: peer.name,
                symbol: peer.platform.symbolName,
                snapshot: video,
                canControl: peer.canControlRemote,
                playHere: status?.activeHandoff.map { payload in { playHere(payload, from: peer) } }
            ) { command in
                Task { await manager.sendVideoCommand(command, to: peer) }
            }
        } else if let snapshot = status?.music, let song = snapshot.current {
            NowPlayingRow(deviceName: peer.name, symbol: peer.platform.symbolName) {
                Text(song.Name).font(.headline).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if peer.canControlRemote {
                    Button {
                        manager.selectRemoteMusicTarget(peer)
                    } label: {
                        Label(String(localized: "Control Music", comment: "Now Playing: control a paired device's music from here"), systemImage: "airplayaudio")
                    }
                }
            }
        } else {
            NowPlayingRow(deviceName: peer.name, symbol: peer.platform.symbolName) {
                Text("Not playing")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Moves what `peer` plays to this device: it opens here where the peer was, and the peer stops.
    private func playHere(_ payload: PeerHandoffPayload, from peer: PairedPeer) {
        Task {
            _ = await manager.sendVideoCommand(.pause, to: peer)
            switch payload {
            case .libraryItem(let id, _, let position):
                LibraryHandoff.receiveDirect(itemId: id, play: true, startSeconds: position)
            case .link(let url, _, let position):
                NotificationCenter.default.post(name: SceneDelegate.sharedURLNotification,
                                                object: LibraryHandoff.link(url, at: position))
            case .music:
                return
            }
            _ = await manager.sendVideoCommand(.stop, to: peer)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.weight(.semibold))
            content()
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }
}

/// A card: device glyph and name on top, then its content.
private struct NowPlayingRow<Content: View>: View {
    let deviceName: String
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(deviceName.uppercased(), systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
        #if os(tvOS)
        .focusSection()
        #endif
    }
}

/// A video or film, here or on a paired device, with its transport.
struct NowPlayingVideoCard: View {
    let deviceName: String
    let symbol: String
    let snapshot: PeerVideoSnapshot
    let canControl: Bool
    var playHere: (() -> Void)? = nil
    let send: (PeerVideoCommand) -> Void

    #if !os(tvOS)
    @State private var scrubbing: Double?
    #endif

    var body: some View {
        NowPlayingRow(deviceName: deviceName, symbol: symbol) {
            Text(snapshot.title).font(.headline).lineLimit(2)
            if let subtitle = snapshot.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let position = snapshot.position(at: context.date)
                VStack(alignment: .leading, spacing: 4) {
                    timeline(position)
                    HStack {
                        Text(Self.clock(position))
                        Spacer()
                        if snapshot.durationSeconds > 0 {
                            Text("-" + Self.clock(max(0, snapshot.durationSeconds - position)))
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            if canControl {
                HStack(spacing: 20) {
                    control("gobackward.10", String(localized: "Back 10 Seconds")) { send(.skip(seconds: -10)) }
                    control(snapshot.isPaused ? "play.fill" : "pause.fill",
                            snapshot.isPaused ? String(localized: "Play") : String(localized: "Pause")) {
                        send(snapshot.isPaused ? .play : .pause)
                    }
                    control("goforward.10", String(localized: "Forward 10 Seconds")) { send(.skip(seconds: 10)) }
                    Spacer(minLength: 0)
                    control("stop.fill", String(localized: "Stop", comment: "Now Playing: end playback and close the player")) { send(.stop) }
                }
                .buttonStyle(.bordered)
                if let playHere {
                    Button(action: playHere) {
                        Label(String(localized: "Play on This Device", comment: "Now Playing: move a paired device's video to this device"), systemImage: "arrow.down.to.line")
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder
    private func timeline(_ position: Double) -> some View {
        let total = max(snapshot.durationSeconds, 1)
        #if os(tvOS)
        ProgressView(value: min(position, total), total: total)
        #else
        if canControl, snapshot.durationSeconds > 0 {
            Slider(value: Binding(get: { scrubbing ?? min(position, total) }, set: { scrubbing = $0 }),
                   in: 0...total) { editing in
                if !editing, let target = scrubbing {
                    send(.seek(seconds: target))
                    scrubbing = nil
                }
            }
        } else {
            ProgressView(value: min(position, total), total: total)
        }
        #endif
    }

    private func control(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(minWidth: 28)
        }
        .accessibilityLabel(label)
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// The music session: this device's music, or the paired device it controls.
private struct NowPlayingMusicCard: View {
    private let music = JellyfinMusicSession.shared
    @Bindable private var manager = PeerDeviceManager.shared

    var body: some View {
        let target = manager.activeMusicTarget
        NowPlayingRow(deviceName: target?.name ?? PeerDeviceManager.localDeviceName,
                      symbol: target?.platform.symbolName ?? PeerPlatform.current.symbolName) {
            if let song = music.current {
                Text(song.Name).font(.headline).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let total = max(music.duration, 1)
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: min(music.currentTime, total), total: total)
                    HStack {
                        Text(NowPlayingVideoCard.clock(music.currentTime))
                        Spacer()
                        Text("-" + NowPlayingVideoCard.clock(max(0, music.duration - music.currentTime)))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 20) {
                Button { music.previous() } label: { Image(systemName: "backward.fill") }
                    .accessibilityLabel(String(localized: "Previous"))
                Button { music.toggle() } label: { Image(systemName: music.isPlaying ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(music.isPlaying ? String(localized: "Pause") : String(localized: "Play"))
                Button { music.next() } label: { Image(systemName: "forward.fill") }
                    .accessibilityLabel(String(localized: "Next"))
                Spacer(minLength: 0)
                if music.isRemote {
                    Button {
                        manager.selectLocalMusicPlayback()
                    } label: {
                        Label(String(localized: "Back to This Device", comment: "Now Playing: stop controlling another device's music"), systemImage: PeerPlatform.current.symbolName)
                    }
                }
            }
            .buttonStyle(.bordered)
        }
    }
}
