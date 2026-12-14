/*
 Hypnos - One AirPlay-style output picker for every player (video, film, music)

 The button wears the AirPlay glyph and opens a list with three kinds of rows:
 - **AirPlay** (iOS, macOS): opens the system's own route picker, so real AirPlay receivers
   are the system's, not a copy of its list. visionOS has no public route picker.
 - **Your devices**: paired Convolution instances (RAVECompanion peers).
 - **Nearby**: Convolution instances found over Bonjour that are *not* paired yet. A row shows
   only the device's name (what it is playing is only ever asked of a paired peer). Choosing one
   starts the six-digit pairing, then carries out the action that was chosen.
 */

import RAVECompanion
import SwiftUI
#if os(iOS) || os(macOS)
import AVKit
#endif

/// What the picker does when a device is chosen.
enum PlaybackDevicePurpose {
    /// Send the current video / film to the device. `makePayload` is read at the moment of choosing.
    case video(makePayload: () -> PeerHandoffPayload?, onSent: (() -> Void)?)
    /// Choose where music plays and is controlled from.
    case music
}

struct PlaybackDevicePicker: View {
    let purpose: PlaybackDevicePurpose
    var compact: Bool = true

    @Bindable private var manager = PeerDeviceManager.shared
    private let music = JellyfinMusicSession.shared
    @State private var showsList = false
    @State private var pairTarget: PairedDevicesSection.PendingPairTarget?
    @State private var pairedHostID: String?
    @State private var pendingAction: ((PairedPeer) -> Void)?
    @State private var airPlayTrigger = 0
    /// True inside a player's More popover, where an accessory needs its title as well as its icon.
    @Environment(\.ravePlayerControlsInMenu) private var inMenu

    private var isMusic: Bool {
        if case .music = purpose { return true }
        return false
    }

    private var remoteActive: Bool { isMusic && music.isRemote }

    var body: some View {
        Button { showsList.toggle() } label: { label }
            .accessibilityLabel(remoteActive
                ? String(localized: "Playing on \(music.remoteTargetName ?? "Remote Device")", comment: "Output picker accessibility")
                : String(localized: "AirPlay and Devices", comment: "Output picker accessibility"))
            .devicePickerPresentation(isPresented: $showsList) { list }
            .sheet(item: $pairTarget, onDismiss: finishPairing) { target in
                PeerPairingRequestSheet(target: target) { pairTarget = nil }
            }
    }

    @ViewBuilder
    private var label: some View {
        let symbol = isMusic ? "airplayaudio" : "airplayvideo"
        if inMenu {
            // In More the icon alone is an unnamed row; the bar keeps the icon only.
            Label(String(localized: "AirPlay and Devices", comment: "Output picker accessibility"), systemImage: symbol)
                .labelStyle(.titleAndIcon)
        } else if compact || !remoteActive {
            Image(systemName: symbol)
                .foregroundStyle(remoteActive ? Color.accentColor : .primary)
        } else {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(music.remoteTargetName ?? String(localized: "Remote", comment: "Output picker"))
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.accentColor)
        }
    }

    // MARK: - The list

    private var list: some View {
        let nearby = manager.locator.nearby.filter { host in
            host.macID != manager.localDeviceID && !manager.peers.contains { $0.id == host.macID }
        }
        let onlineIDs = Set(manager.locator.nearby.map(\.macID))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                thisDeviceCard
                Divider()
                if isMusic {
                    row(
                        title: PeerDeviceManager.localDeviceName,
                        symbol: PeerPlatform.current.symbolName,
                        selected: !music.isRemote,
                        showsVolume: !music.isRemote
                    ) {
                        manager.selectLocalMusicPlayback()
                        showsList = false
                    }
                }

                #if os(iOS) || os(macOS)
                header(String(localized: "AirPlay", comment: "Output picker section"))
                row(
                    title: String(localized: "AirPlay Devices…", comment: "Output picker: opens the system AirPlay list"),
                    symbol: isMusic ? "airplayaudio" : "airplayvideo",
                    selected: false
                ) { airPlayTrigger += 1 }
                    .background(AirPlayRouteTrigger(trigger: airPlayTrigger, prefersVideo: !isMusic))
                #endif

                if !manager.peers.isEmpty {
                    header(String(localized: "Switch to:", comment: "Output picker section: paired devices"))
                    ForEach(manager.peers) { peer in
                        let usable = isUsable(peer)
                        row(
                            title: peer.name,
                            symbol: peer.platform.symbolName,
                            subtitle: onlineIDs.contains(peer.id) ? nil : String(localized: "Not found nearby", comment: "Output picker: paired device not seen on the network"),
                            selected: isMusic && manager.activeMusicTargetID == peer.id
                        ) {
                            guard usable else { return }
                            showsList = false
                            perform(on: peer)
                        }
                        .opacity(usable ? 1 : 0.45)
                    }
                }

                if !nearby.isEmpty {
                    header(String(localized: "Nearby", comment: "Output picker section: unpaired devices"))
                    ForEach(nearby) { host in
                        // Name only: nothing about what the device is playing is shown before pairing.
                        row(
                            title: host.name,
                            symbol: "wave.3.right",
                            subtitle: String(localized: "Tap to pair", comment: "Output picker: unpaired device"),
                            selected: false
                        ) {
                            showsList = false
                            pairedHostID = host.macID
                            pendingAction = { peer in perform(on: peer) }
                            pairTarget = .nearby(host)
                        }
                    }
                }

                if manager.peers.isEmpty && nearby.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for Convolution devices…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, maxWidth: 420, maxHeight: 460)
        .onAppear { manager.locator.startBrowsing() }
        .onDisappear { manager.locator.stopBrowsing() }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }

    private var nowPlayingTitle: String? {
        switch purpose {
        case .music: music.current?.Name
        case .video(let makePayload, _): makePayload()?.title
        }
    }

    /// Top of the list, as in the system's Now Playing output sheet: this device and what it plays.
    private var thisDeviceCard: some View {
        HStack(spacing: 12) {
            Image(systemName: PeerPlatform.current.symbolName)
                .font(.title2)
                .frame(width: 52, height: 52)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(PeerDeviceManager.localDeviceName.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(nowPlayingTitle ?? String(localized: "Not Playing", comment: "Output picker: nothing is playing"))
                    .font(.title3)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private func row(title: String, symbol: String, subtitle: String? = nil, selected: Bool,
                     showsVolume: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if showsVolume {
                    #if !os(tvOS)
                    Slider(value: Binding(get: { music.volume }, set: { music.setVolume($0) }), in: 0...1)
                        .frame(width: 110)
                    #endif
                }
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func isUsable(_ peer: PairedPeer) -> Bool {
        isMusic ? peer.canControlRemote : peer.canHandoffRemote
    }

    private func perform(on peer: PairedPeer) {
        switch purpose {
        case .video(let makePayload, let onSent):
            guard let payload = makePayload() else { return }
            Task {
                if await manager.sendHandoff(payload, to: peer) { onSent?() }
            }
        case .music:
            // A tile switches *control* to that device; nothing is handed off. (Moving a queue is the
            // Now Playing hand-off, and checkbox rows are for streaming to speakers.)
            manager.selectRemoteMusicTarget(peer, handoffCurrentQueue: false)
        }
    }

    /// After the pairing sheet closes: if the device is now paired, do what was chosen.
    private func finishPairing() {
        defer { pairedHostID = nil; pendingAction = nil }
        guard let id = pairedHostID, let action = pendingAction,
              let peer = manager.peers.first(where: { $0.id == id }), isUsable(peer) else { return }
        action(peer)
    }
}

// MARK: - Presentation

private extension View {
    /// A popover where the platform has one; a sheet on tvOS.
    @ViewBuilder
    func devicePickerPresentation<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        sheet(isPresented: isPresented, content: content)
        #else
        popover(isPresented: isPresented, content: content)
        #endif
    }
}

// MARK: - System AirPlay list

#if os(iOS)
/// An invisible `AVRoutePickerView` whose button is pressed when `trigger` changes, so a row in
/// our own list opens the system's AirPlay sheet.
private struct AirPlayRouteTrigger: UIViewRepresentable {
    let trigger: Int
    let prefersVideo: Bool

    final class Coordinator { var last = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = prefersVideo
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        guard trigger != context.coordinator.last else { return }
        context.coordinator.last = trigger
        view.prioritizesVideoDevices = prefersVideo
        func press(_ v: UIView) -> Bool {
            if let button = v as? UIButton { button.sendActions(for: .touchUpInside); return true }
            return v.subviews.contains(where: press)
        }
        _ = press(view)
    }
}
#elseif os(macOS)
private struct AirPlayRouteTrigger: NSViewRepresentable {
    let trigger: Int
    let prefersVideo: Bool

    final class Coordinator { var last = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.alphaValue = 0.01
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        guard trigger != context.coordinator.last else { return }
        context.coordinator.last = trigger
        func press(_ v: NSView) -> Bool {
            if let button = v as? NSButton { button.performClick(nil); return true }
            return v.subviews.contains(where: press)
        }
        _ = press(view)
    }
}
#endif
