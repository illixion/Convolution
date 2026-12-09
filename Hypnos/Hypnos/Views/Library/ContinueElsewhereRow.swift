/*
 Hypnos - "Continue on This Device": what paired Convolution devices are playing

 Stateless peer-to-peer replacement for `ServerHandoff`, at the top of the Library home
 on every platform (macOS, visionOS, iOS, tvOS). Queries paired devices directly over
 RAVECompanion TLS-PSK channels — no server backend, no polling tables. Supports Library
 films/shows, links (YouTube/Stash/streams), and music queues.
 */

import SwiftUI

struct ContinueElsewhereRow: View {
    let playback: LibraryPlayback
    @Environment(\.scenePhase) private var scenePhase
    private let peerManager = PeerDeviceManager.shared

    var body: some View {
        let statuses = peerManager.peerStatuses.filter { $0.activeHandoff != nil }
        VStack(alignment: .leading, spacing: 0) {
            if !statuses.isEmpty {
                content(statuses)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: statuses)
        .task(id: peerManager.peers.map(\.id)) {
            while !Task.isCancelled {
                await peerManager.refreshPeerStatuses()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await peerManager.refreshPeerStatuses() } }
        }
    }

    private func content(_ statuses: [PeerPlaybackStatus]) -> some View {
        #if os(tvOS)
        let inset: CGFloat = 90
        #else
        let inset: CGFloat = 20
        #endif
        return VStack(alignment: .leading, spacing: 14) {
            Text("Continue on This Device", comment: "Library home row: media another paired device is playing")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, inset)
            ScrollView(.horizontal) {
                HStack(spacing: 24) {
                    ForEach(statuses, id: \.peerID) { status in
                        Button { open(status) } label: { card(status) }
                            #if os(tvOS)
                            .buttonStyle(.card)
                            #else
                            .buttonStyle(.bordered)
                            #endif
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func card(_ status: PeerPlaybackStatus) -> some View {
        let handoff = status.activeHandoff
        let isMusic: Bool = {
            if case .music = handoff { return true }
            return false
        }()
        let title = handoff?.title ?? ""
        return HStack(spacing: 14) {
            Image(systemName: isMusic ? "music.note" : "play.circle.fill")
                .font(.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(title.isEmpty ? String(localized: "Playing now", comment: "A device is playing, title unknown") : title)
                    .font(.headline)
                    .lineLimit(1)
                Text(Self.subtitle(status))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minWidth: 280, alignment: .leading)
    }

    static func subtitle(_ status: PeerPlaybackStatus) -> String {
        let device = status.peerName.isEmpty
            ? String(localized: "Another device", comment: "Handoff: a device with no name")
            : status.peerName
        let pos = status.activeHandoff?.positionSeconds ?? 0
        guard pos >= 5 else { return device }
        let total = Int(pos)
        let clock = total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
        return "\(device) · \(clock)"
    }

    private func open(_ status: PeerPlaybackStatus) {
        guard let handoff = status.activeHandoff else { return }
        Task {
            switch handoff {
            case .libraryItem(let id, _, _):
                guard let library = LibraryService.current(), let item = try? await library.item(id: id) else { return }
                await playback.play(item)
            case .link(let url, _, _):
                NotificationCenter.default.post(name: SceneDelegate.sharedURLNotification, object: url)
            case .music(let queue, let currentIndex, let positionSeconds, _):
                // If we have control privilege on the peer, let the user pull music locally directly.
                if PeerDeviceManager.shared.activeMusicTargetID != nil {
                    PeerDeviceManager.shared.selectLocalMusicPlayback()
                }
                JellyfinMusicSession.shared.applyRemoteCommand(
                    .play(tracks: queue, startIndex: currentIndex, startPosition: positionSeconds)
                )
            }
        }
    }
}
