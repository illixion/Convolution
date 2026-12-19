/*
 Hypnos - taking the YouTube sign-in from a paired device (sideload builds only: `HYPNOS_YOUTUBE`)

 The way to sign in on an Apple TV: its private web view froze on Google's page, so tvOS never opens
 one and is handed the account instead. Another paired Convolution signs in to a throwaway session
 and sends it (Settings → YouTube → Transfer Sign-In); this list is where a device allows that,
 per peer. Everything else is `PeerDeviceManager`'s and `YouTubeAccount.importSession`'s.
 */

#if HYPNOS_YOUTUBE

import SwiftUI

/// Steps and a per-device switch for receiving the sign-in. Rows of a `Form`/`List`.
struct YouTubeReceiveSignIn: View {
    @Bindable private var manager = PeerDeviceManager.shared
    @State private var account = YouTubeAccount.shared

    /// Only a device that can sign in (not an Apple TV) is worth a switch.
    static func senders(in peers: [PairedPeer]) -> [PairedPeer] { peers.filter(\.canSendYouTubeSession) }
    private var senders: [PairedPeer] { Self.senders(in: manager.peers) }

    var body: some View {
        Group {
            if senders.isEmpty {
                Text("No paired iPhone, iPad, Mac or Vision Pro yet. Pair one with this device in Settings → Paired Devices, then come back here.")
            } else {
                ForEach(senders) { peer in
                    Toggle(isOn: Binding(
                        get: { peer.inboundGrants.contains(.accounts) },
                        set: { manager.setInboundAccountsAllowed($0, for: peer.id) }
                    )) {
                        Label("Accept from \(peer.name)", systemImage: peer.platform.symbolName)
                    }
                }
                if account.isSignedIn != true {
                    Label("Waiting for a device to send it…", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task { await account.refresh() }
    }

    /// The steps, in words, for the footer or description.
    static let steps = String(localized: "1. Turn on the device below.\n2. On that device, open Settings → YouTube → Transfer Sign-In and sign in to YouTube.\n3. Choose Send To and pick this device. It signs in here by itself.", comment: "YouTube sign-in transfer steps")
}

#endif
