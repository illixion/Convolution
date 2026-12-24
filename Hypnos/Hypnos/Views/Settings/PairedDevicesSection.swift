/*
 Hypnos - Settings → Paired Devices (macOS, visionOS, iOS, tvOS)

 Pair Convolution instances using RAVECompanion's six-digit comparison.
 Pairing is mutual: both devices trust each other on a single pair, and the
 origin device's connection prompt lets the user choose whether the other
 machine should also receive remote control privileges over this device.
 */

import RAVECompanion
import RAVEUI
import SwiftUI

struct PairedDevicesSection: View {
    @Bindable private var manager = PeerDeviceManager.shared
    @State private var pairAddress = ""
    @State private var addressError: String?
    @State private var copiedLink = false
    @State private var pendingTarget: PendingPairTarget?

    enum PendingPairTarget: Identifiable {
        case nearby(RAVECompanionLocator.NearbyHost)
        case address(String)

        var id: String {
            switch self {
            case .nearby(let host): "nearby:\(host.macID)"
            case .address(let text): "addr:\(text)"
            }
        }

        var displayName: String {
            switch self {
            case .nearby(let host): host.name
            case .address(let text): text
            }
        }
    }

    var body: some View {
        Group {
            if !manager.peers.isEmpty {
                #if os(tvOS)
                // A row holding several controls is one focus tile on tvOS (it turned white and nothing in it
                // could be reached), so every switch and button is a row of its own, under the device's name.
                ForEach(manager.peers) { peer in
                    Section {
                        peerControls(peer)
                    } header: {
                        Label(peer.name, systemImage: peer.platform.symbolName)
                    } footer: {
                        Text(privilegeSummary(for: peer))
                    }
                }
                #else
                Section {
                    ForEach(manager.peers) { peer in
                        peerRow(peer)
                    }
                } header: {
                    Text("Paired Devices")
                } footer: {
                    Text("Paired devices trust each other directly over encrypted local or Tailscale connections — no server backend required. You can change remote control privileges for each device at any time.")
                }
                #endif
            }

            Section {
            let nearbyHosts = manager.locator.nearby.filter { $0.macID != manager.localDeviceID }
            if nearbyHosts.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for nearby Convolution devices…")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(nearbyHosts) { host in
                    let alreadyPaired = manager.peers.contains { $0.id == host.macID }
                    Button {
                        pendingTarget = .nearby(host)
                    } label: {
                        HStack {
                            Label(host.name, systemImage: "desktopcomputer")
                            Spacer()
                            Text(alreadyPaired
                                 ? String(localized: "Re-pair", comment: "Paired devices action")
                                 : String(localized: "Pair…", comment: "Paired devices action"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            #if !os(tvOS)
            HStack {
                TextField("LAN or Tailscale address (e.g. servo.local or 100.x.y.z)", text: $pairAddress)
                    .textFieldTapTarget()
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Pair…") {
                    let trimmed = pairAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard PeerDeviceManager.pairLink(from: trimmed) != nil else {
                        addressError = String(localized: "Enter a valid IP address, hostname, or hypnos://pair link.", comment: "Pairing address error")
                        return
                    }
                    addressError = nil
                    pendingTarget = .address(trimmed)
                }
                .disabled(pairAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let addressError {
                Text(addressError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            #endif
        } header: {
            Text("Pair a Device")
        } footer: {
            Text("Open Convolution on the other device (Mac, Vision Pro, iPhone, iPad, Apple TV, or Servo) to pair. Both screens will show the same six digits.")
        }

        #if !os(tvOS)
        Section {
            if let url = manager.directPairLink {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedLink = true
                } label: {
                    Label(
                        copiedLink
                            ? String(localized: "Copied Pairing Link", comment: "Pairing link copied")
                            : String(localized: "Copy This Device's Pairing Link", comment: "Copy pairing link"),
                        systemImage: copiedLink ? "checkmark" : "doc.on.doc"
                    )
                }
            }
            let addresses = PeerLocalAddresses.reachableIPv4()
            if !addresses.isEmpty {
                LabeledContent("This Device's Addresses") {
                    Text(addresses.joined(separator: ", "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text("This Device")
        } footer: {
            Text("Use this address or link from another device when Bonjour discovery isn't available (for example over Tailscale).")
        }
        #endif
        }
        .sheet(item: $pendingTarget) { target in
            PeerPairingRequestSheet(target: target) {
                pendingTarget = nil
                pairAddress = ""
            }
        }
        .onAppear { manager.locator.startBrowsing() }
        .onDisappear { manager.locator.stopBrowsing() }
    }

    @ViewBuilder
    private func peerRow(_ peer: PairedPeer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: peer.platform.symbolName)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name)
                        .font(.headline)
                    Text(privilegeSummary(for: peer))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if manager.activeMusicTargetID == peer.id {
                    Label("Active", systemImage: "hifispeaker.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }

            peerControls(peer)
        }
        .padding(.vertical, 4)
    }

    /// The switches and Unpair for one device: stacked in a row elsewhere, separate rows on tvOS.
    @ViewBuilder
    private func peerControls(_ peer: PairedPeer) -> some View {
        Toggle(
            "Allow \(peer.name) to control this device",
            isOn: Binding(
                get: { peer.allowsInboundControl },
                set: { manager.setInboundControlAllowed($0, for: peer.id) }
            )
        )
        .font(.subheadline)

        #if HYPNOS_YOUTUBE
        // Not offered for an Apple TV: it has no browser to sign in with, so it never sends.
        if YouTubeAccount.sessionTransferEnabled, peer.canSendYouTubeSession {
            Toggle(
                "Allow \(peer.name) to send its YouTube sign-in to this device",
                isOn: Binding(
                    get: { peer.inboundGrants.contains(.accounts) },
                    set: { manager.setInboundAccountsAllowed($0, for: peer.id) }
                )
            )
            .font(.subheadline)
        }
        #endif

        Button(role: .destructive) {
            manager.unpair(peerID: peer.id)
        } label: {
            Label("Unpair \(peer.name)", systemImage: "trash")
        }
        .font(.subheadline)
    }

    private func privilegeSummary(for peer: PairedPeer) -> String {
        let canWeControl = peer.canControlRemote
            ? String(localized: "Can control remotely", comment: "Peer privilege summary")
            : String(localized: "Handoff only", comment: "Peer privilege summary")
        let addrs = peer.allAddresses.prefix(2).joined(separator: ", ")
        return addrs.isEmpty ? canWeControl : "\(canWeControl) · \(addrs)"
    }
}

/// Wrapper page for SettingsTabView navigation.
struct PairedDevicesSettingsPage: View {
    @Bindable private var manager = PeerDeviceManager.shared
    @State private var pendingTarget: PairedDevicesSection.PendingPairTarget?

    var body: some View {
        Form {
            PairedDevicesSection()
        }
        .navigationTitle("Paired Devices")
        .onAppear { manager.locator.startBrowsing() }
        .onDisappear { manager.locator.stopBrowsing() }
    }
}

/// Origin device's connection prompt: lets the user choose whether to grant remote control
/// privileges back to the target device before/during pairing, then displays the 6-digit code.
struct PeerPairingRequestSheet: View {
    let target: PairedDevicesSection.PendingPairTarget
    let onDismiss: () -> Void

    @Bindable private var manager = PeerDeviceManager.shared
    @State private var allowReverseControl = false
    @State private var started = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.accentColor)

                Text("Pair with \(target.displayName)")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)

                if !started {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("Allow \(target.displayName) to control this device", isOn: $allowReverseControl)
                        Text("Both devices will trust each other for Handoff. Turn this on to also allow \(target.displayName) to remotely control music playback on this device.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

                    Button {
                        beginPairing()
                    } label: {
                        Text("Connect & Pair")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else if let session = manager.outgoingPairing {
                    pairingStateView(session)
                }
            }
            .padding(24)
            .frame(minWidth: 340, maxWidth: 460)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        manager.cancelOutgoingPairing()
                        onDismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func pairingStateView(_ session: OutgoingPairingSession) -> some View {
        switch session.client.state {
        case .idle, .waitingForHost:
            VStack(spacing: 12) {
                ProgressView()
                Text("Waiting for \(session.targetName)…")
                    .foregroundStyle(.secondary)
                Text("Make sure Convolution is open on \(session.targetName).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

        case .confirming(let code):
            VStack(spacing: 12) {
                Text("Confirm this code on \(session.targetName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(verbatim: code)
                    .font(.system(size: 42, weight: .bold, design: .monospaced))
                    .tracking(6)
                    .padding(.vertical, 8)
                Text(session.allowReverseControl
                     ? "Will allow \(session.targetName) to control this device."
                     : "Handoff only from \(session.targetName) to this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        case .paired:
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.green)
                Text(session.statusMessage ?? String(localized: "Paired with \(session.targetName).", comment: "Pairing complete"))
                    .multilineTextAlignment(.center)
                Button("Done") {
                    manager.cancelOutgoingPairing()
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
            }

        case .failed(let reason):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") {
                    started = false
                    manager.cancelOutgoingPairing()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func beginPairing() {
        started = true
        switch target {
        case .nearby(let host):
            manager.beginPairing(nearby: host, allowReverseControl: allowReverseControl)
        case .address(let text):
            _ = manager.beginPairing(addressText: text, allowReverseControl: allowReverseControl)
        }
    }
}
