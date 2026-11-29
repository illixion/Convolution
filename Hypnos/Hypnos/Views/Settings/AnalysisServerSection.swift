import RAVECompanion
import SwiftUI

/// Settings for Vergence Compute Assist servers (`AnalysisCoordinator`):
/// - Supports multiple servers in user-chosen priority order (highest priority first).
/// - Automatically prefers same-LAN addresses, falls back to Tailscale (`100.64.0.0/10`) when away,
///   and wakes sleeping LAN machines via Wake-on-LAN (MAC) and macOS TCP-SYN knock (`macwake`).
struct AnalysisServerSection: View {
    @State private var servers: [AnalysisServer] = AnalysisServerStore.servers()
    @State private var pairAddress = ""
    @State private var manualURL = ""
    @State private var manualToken = ""
    @State private var showManualToken = false
    @State private var pairing: RAVEPairingClient<AnalysisPairing.Grant>?
    @State private var locator = RAVECompanionLocator(
        namespace: AnalysisPairing.namespace,
        deviceID: AnalysisPairing.deviceID,
        deviceName: { AnalysisPairing.deviceName }
    )
    @State private var pairingDeviceID = ""
    @State private var message: String?
    @State private var checkingID: String?
    @State private var serverMessages: [String: String] = [:]
    @State private var editingServer: AnalysisServer?

    var body: some View {
        if !servers.isEmpty {
            Section {
                ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                    serverRow(server, index: index)
                }
                .onMove { source, destination in
                    AnalysisServerStore.move(fromOffsets: source, toOffset: destination)
                    reload()
                }
            } header: {
                Text("Compute Assist Servers (Priority Order)")
            } footer: {
                Text("Tried from top to bottom. On your home network, sleeping servers are woken automatically (Wake-on-LAN for PCs, network wake for Macs). Away from home, Tailscale is used automatically when detected.")
            }
        }

        Section {
            pairRows
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text(servers.isEmpty ? "Analysis Server" : "Add Another Server")
        } footer: {
            if servers.isEmpty {
                Text("A Vergence analysis server lets other computers prepare Smooth Motion, AI 3D depth and AI HDR highlights while a video plays, starting where you are watching. Pair with a computer listed nearby, or by its LAN or Tailscale address: both screens show the same six digits.")
            }
        }
        .onAppear {
            reload()
            locator.startBrowsing()
        }
        .onDisappear { locator.stopBrowsing() }

        Section {
            Button {
                showManualToken.toggle()
            } label: {
                HStack {
                    Text("Add by URL & Token")
                    Spacer()
                    Image(systemName: showManualToken ? "chevron.up" : "chevron.down")
                        .foregroundStyle(.secondary)
                }
            }
            if showManualToken {
                TextField("Server (http://host:8420)", text: $manualURL)
                    .textFieldTapTarget()
                    .textContentType(.URL)
                    #if !os(macOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField("Token", text: $manualToken)
                    .textFieldTapTarget()
                Button("Add Token Server") { addManualServer() }
                    .disabled(manualURL.trimmingCharacters(in: .whitespaces).isEmpty || manualToken.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } footer: {
            Text("Instead of pairing: a server's HTTP address and a play token from `vergenced token add`.")
        }
        .sheet(item: $editingServer) { server in
            AnalysisServerEditSheet(server: server) { updated in
                AnalysisServerStore.upsert(updated)
                Task { await AnalysisServerResolver.shared.invalidate() }
                reload()
            }
        }
    }

    @ViewBuilder
    private func serverRow(_ server: AnalysisServer, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: "#\(index + 1)")
                    .font(.caption.monospacedDigit().bold())
                    .foregroundStyle(.secondary)
                Text(server.name.isEmpty ? "Vergence" : server.name)
                    .font(.headline)
                    .foregroundStyle(server.isEnabled ? .primary : .secondary)
                Spacer()
                Text(badgeText(for: server))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            let details = routeSummary(for: server)
            if !details.isEmpty {
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let status = serverMessages[server.id] {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button(checkingID == server.id ? "Checking…" : "Check") {
                    check(server)
                }
                .disabled(checkingID != nil)

                if index > 0 {
                    Button {
                        AnalysisServerStore.move(id: server.id, by: -1)
                        Task { await AnalysisServerResolver.shared.invalidate() }
                        reload()
                    } label: {
                        Label("Up", systemImage: "arrow.up")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Move \(server.name) higher priority")
                }

                if index < servers.count - 1 {
                    Button {
                        AnalysisServerStore.move(id: server.id, by: 1)
                        Task { await AnalysisServerResolver.shared.invalidate() }
                        reload()
                    } label: {
                        Label("Down", systemImage: "arrow.down")
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Move \(server.name) lower priority")
                }

                Button("Edit") {
                    editingServer = server
                }

                Spacer()

                Button(server.isEnabled ? "Disable" : "Enable") {
                    AnalysisServerStore.update(id: server.id) { $0.isEnabled.toggle() }
                    Task { await AnalysisServerResolver.shared.invalidate() }
                    reload()
                }

                Button("Forget", role: .destructive) {
                    AnalysisServerStore.remove(id: server.id)
                    Task { await AnalysisServerResolver.shared.invalidate() }
                    serverMessages.removeValue(forKey: server.id)
                    reload()
                }
            }
            .buttonStyle(.borderless)
            .font(.footnote)
        }
        .padding(.vertical, 4)
    }

    private func badgeText(for server: AnalysisServer) -> String {
        var parts: [String] = []
        if !server.isEnabled { parts.append(String(localized: "Disabled", comment: "Analysis server badge: turned off.")) }
        switch server.kind {
        case .paired: parts.append(String(localized: "Paired", comment: "Analysis server badge: connected by pairing."))
        case .http: parts.append(String(localized: "Token", comment: "Analysis server badge: connected with an access token."))
        }
        if let platform = server.platform {
            switch platform {
            case "macos": parts.append("Mac")
            case "windows": parts.append("PC")
            case "linux": parts.append("Linux")
            default: parts.append(platform)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func routeSummary(for server: AnalysisServer) -> String {
        var parts: [String] = []
        if let lan = server.lanAddresses.first { parts.append("LAN: \(lan)") }
        if let ts = server.tailscaleAddresses.first { parts.append("Tailscale: \(ts)") }
        if let mac = server.macAddresses.first { parts.append("WoL: \(mac)") }
        else if server.wakeEnabled, server.platform == "macos" { parts.append(String(localized: "Mac wake", comment: "Analysis server route: this device can wake the Mac over the network.")) }
        if !server.wakeEnabled { parts.append(String(localized: "Wake off", comment: "Analysis server route: waking it over the network is turned off.")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var pairRows: some View {
        switch pairing?.state {
        case .waitingForHost:
            HStack {
                ProgressView()
                Text("Reaching the computer…")
            }
            Button("Cancel", role: .cancel) { stopPairing() }
        case .confirming(let code):
            VStack(alignment: .leading, spacing: 6) {
                Text(spaced(code)).font(.system(.largeTitle, design: .monospaced)).bold()
                Text("Check that the computer shows the same code, then choose Pair there.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel) { stopPairing() }
        default:
            nearbyRows
            TextField("LAN or Tailscale address, or vergence:// link", text: $pairAddress)
                .textFieldTapTarget()
                #if !os(macOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("Pair") { startPairing() }
                .disabled(AnalysisPairing.link(from: pairAddress) == nil)
        }
    }

    @ViewBuilder private var nearbyRows: some View {
        let pairedIDs = Set(servers.compactMap { server -> String? in
            if case .paired(let info) = server.kind { return info.hostID }
            return nil
        })
        let available = locator.nearby.filter { !pairedIDs.contains($0.id) }
        if available.isEmpty {
            HStack {
                ProgressView()
                Text(servers.isEmpty
                     ? "Looking for computers running Vergence…"
                     : "Looking for other computers running Vergence…")
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(available) { host in
                Button { startPairing(host: host) } label: {
                    HStack {
                        Text(host.name)
                        Spacer()
                        Text("Pair").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func reload() {
        servers = AnalysisServerStore.servers()
    }

    private func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    private func startPairing() {
        guard let link = AnalysisPairing.link(from: pairAddress) else { return }
        begin(RAVEPairingClient<AnalysisPairing.Grant>(
            locator: locator, link: link, deviceName: AnalysisPairing.deviceName, requested: [.play]
        ))
    }

    private func startPairing(host: RAVECompanionLocator.NearbyHost) {
        if let link = host.directPairLink(AnalysisPairing.namespace) {
            begin(RAVEPairingClient<AnalysisPairing.Grant>(
                locator: locator, link: link, deviceName: AnalysisPairing.deviceName, requested: [.play]
            ))
        } else {
            begin(RAVEPairingClient<AnalysisPairing.Grant>(
                locator: locator, host: host, deviceName: AnalysisPairing.deviceName, requested: [.play]
            ))
        }
    }

    private func begin(_ client: RAVEPairingClient<AnalysisPairing.Grant>) {
        message = nil
        pairing = client
        pairingDeviceID = locator.deviceID
        client.start()
        watch(client)
    }

    private func watch(_ client: RAVEPairingClient<AnalysisPairing.Grant>) {
        withObservationTracking {
            _ = client.state
        } onChange: {
            Task { @MainActor in
                guard pairing === client else { return }
                switch client.state {
                case .paired(let grant):
                    let saved = AnalysisPairing.save(grant, deviceID: pairingDeviceID, connectedAddress: client.connectedAddress)
                    pairing = nil
                    pairAddress = ""
                    reload()
                    message = String(localized: "Paired with \(saved.name).", comment: "The argument is a computer's name.")
                    // Immediately probe /v1/health to learn Tailscale IP, MAC, and platform.
                    check(saved)
                case .failed(let reason):
                    pairing = nil
                    message = reason
                case .idle:
                    pairing = nil
                default:
                    watch(client)
                }
            }
        }
    }

    private func stopPairing() {
        pairing?.cancel()
        pairing = nil
    }

    private func addManualServer() {
        let trimmedURL = manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = manualToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL), url.scheme == "http" || url.scheme == "https",
              let host = url.host(), !host.isEmpty else {
            message = String(localized: "Enter a valid http:// or https:// address.")
            return
        }
        var server = AnalysisServer(id: "http-\(UUID().uuidString.prefix(8))", name: host, kind: .http(baseURL: trimmedURL))
        server.mergeAddresses([host])
        AnalysisServerStore.upsert(server, token: trimmedToken)
        manualURL = ""
        manualToken = ""
        showManualToken = false
        reload()
        check(server)
    }

    private func check(_ server: AnalysisServer) {
        checkingID = server.id
        serverMessages[server.id] = String(localized: "Checking (and waking it if it is asleep on the local network)…")
        Task {
            let outcome = await AnalysisCoordinator.checkServer(server)
            checkingID = nil
            serverMessages[server.id] = outcome.message
            reload()
        }
    }
}

/// Sheet to edit a server's display name, Wake-on-LAN MAC address, Tailscale IP, and wake toggle.
private struct AnalysisServerEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var lanText: String
    @State private var tailscaleText: String
    @State private var macText: String
    @State private var wakeEnabled: Bool
    private let original: AnalysisServer
    private let onSave: (AnalysisServer) -> Void

    init(server: AnalysisServer, onSave: @escaping (AnalysisServer) -> Void) {
        self.original = server
        self.onSave = onSave
        _name = State(initialValue: server.name)
        _lanText = State(initialValue: server.lanAddresses.joined(separator: ", "))
        _tailscaleText = State(initialValue: server.tailscaleAddresses.joined(separator: ", "))
        _macText = State(initialValue: server.macAddresses.joined(separator: ", "))
        _wakeEnabled = State(initialValue: server.wakeEnabled)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Name", text: $name)
                    Toggle("Wake automatically on LAN (WoL / Mac wake)", isOn: $wakeEnabled)
                }
                Section {
                    TextField("LAN IPv4 (e.g. 172.20.48.233)", text: $lanText)
                        #if !os(macOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Tailscale IPv4 (e.g. 100.120.197.67)", text: $tailscaleText)
                        #if !os(macOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("MAC address for WoL (e.g. D8:BB:C1:0F:4D:6B)", text: $macText)
                        #if !os(macOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .autocorrectionDisabled()
                } header: {
                    Text("Addresses & Wake-on-LAN")
                } footer: {
                    Text("Filled automatically when the server answers, or enter manually (comma-separated).")
                }
            }
            .navigationTitle("Edit Server")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var updated = original
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedName.isEmpty { updated.name = trimmedName }
                        updated.wakeEnabled = wakeEnabled
                        updated.lanAddresses = splitList(lanText)
                        updated.tailscaleAddresses = splitList(tailscaleText)
                        updated.macAddresses = splitList(macText).map { $0.uppercased() }
                        onSave(updated)
                        dismiss()
                    }
                }
            }
        }
    }

    private func splitList(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}
