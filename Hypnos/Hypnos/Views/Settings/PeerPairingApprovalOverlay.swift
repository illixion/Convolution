/*
 Hypnos - Root-level incoming pairing approval prompt (macOS, visionOS, iOS, tvOS)

 Whenever another Convolution instance initiates pairing with this device, this
 sheet presents the six-digit comparison code and lets the user choose whether
 to grant remote control privileges before approving.
 */

import RAVECompanion
import SwiftUI

struct PeerPairingApprovalHost: ViewModifier {
    @Bindable private var manager = PeerDeviceManager.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $manager.pendingApproval) { approval in
                PeerPairingApprovalSheet(approval: approval)
            }
            .sheet(
                item: Binding(
                    get: {
                        manager.locator.pendingPairLink.map { link in
                            PairedDevicesSection.PendingPairTarget.address(link.url?.absoluteString ?? link.addresses.first ?? "")
                        }
                    },
                    set: { if $0 == nil { manager.locator.pendingPairLink = nil } }
                )
            ) { target in
                PeerPairingRequestSheet(target: target) {
                    manager.locator.pendingPairLink = nil
                }
            }
    }
}

extension View {
    func peerPairingApprovalHost() -> some View {
        modifier(PeerPairingApprovalHost())
    }
}

private struct PeerPairingApprovalSheet: View {
    @Bindable var approval: IncomingPairingApproval

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "person.2.wave.2.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(Color.accentColor)

                Text("Pair with \(approval.deviceName)?")
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text("Check that the same six digits appear on \(approval.deviceName).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Text(verbatim: approval.code)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .tracking(6)
                    .padding(.vertical, 8)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Allow \(approval.deviceName) to control playback here", isOn: $approval.allowControl)
                    Text("When enabled, \(approval.deviceName) can browse your Jellyfin library and play or control music on this device's speakers.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 14) {
                    Button("Decline", role: .cancel) {
                        approval.decline()
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                    Button("Pair") {
                        approval.approve()
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            }
            .padding(24)
            .frame(minWidth: 340, maxWidth: 460)
            .interactiveDismissDisabled()
        }
    }
}
