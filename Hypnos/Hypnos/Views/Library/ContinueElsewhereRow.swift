/*
 Hypnos - "Continue on This Device": what the user's other devices are playing

 The receiving end of `ServerHandoff`, at the top of the Library home on every
 platform. Appears only while another device is playing (the plugin's entries
 last 90 s past their last renewal), refreshes when the app comes to the
 foreground and every 15 s while it is on screen. A Library title resumes from
 the server's position; anything else opens as the link it was published as,
 through the shared-link route. tvOS has no Apple Handoff, so this row is how
 an Apple TV picks up what an iPhone was playing.
 */

import SwiftUI

struct ContinueElsewhereRow: View {
    let playback: LibraryPlayback
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let peers = ServerHandoff.isEnabled ? ServerHandoff.shared.peers : []
        VStack(alignment: .leading, spacing: 0) {
            if !peers.isEmpty {
                content(peers)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: peers)
        .task(id: LibraryService.configurationKey) {
            while !Task.isCancelled {
                await ServerHandoff.shared.refresh()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await ServerHandoff.shared.refresh() } }
        }
    }

    private func content(_ peers: [HandoffPeer]) -> some View {
        #if os(tvOS)
        let inset: CGFloat = 90
        #else
        let inset: CGFloat = 20
        #endif
        return VStack(alignment: .leading, spacing: 14) {
            Text("Continue on This Device", comment: "Library home row: media another of the user's devices is playing")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, inset)
            ScrollView(.horizontal) {
                HStack(spacing: 24) {
                    ForEach(peers) { peer in
                        Button { open(peer) } label: { card(peer) }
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

    private func card(_ peer: HandoffPeer) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "play.circle.fill")
                .font(.title)
            VStack(alignment: .leading, spacing: 4) {
                Text(peer.title.isEmpty ? String(localized: "Playing now", comment: "A device is playing, title unknown") : peer.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(Self.subtitle(peer))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(minWidth: 280, alignment: .leading)
    }

    static func subtitle(_ peer: HandoffPeer) -> String {
        let device = peer.deviceName.isEmpty ? String(localized: "Another device", comment: "Handoff: a device with no name") : peer.deviceName
        guard peer.positionSeconds >= 5 else { return device }
        let total = Int(peer.positionSeconds)
        let clock = total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
        return "\(device) · \(clock)"
    }

    private func open(_ peer: HandoffPeer) {
        Task {
            switch peer.target {
            case .item(let id):
                guard let library = LibraryService.current(), let item = try? await library.item(id: id) else { return }
                await playback.play(item)
            case .link(let url):
                NotificationCenter.default.post(name: SceneDelegate.sharedURLNotification, object: url)
            }
        }
    }
}
