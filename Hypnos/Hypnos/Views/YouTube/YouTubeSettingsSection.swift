/*
 Hypnos - YouTube settings (sideload builds only: `HYPNOS_YOUTUBE`)

 The account (signed in to YouTube's site on this device), the optional
 backend (web-yt-dlp) and SponsorBlock. Shared by every platform's Settings
 screen, like `JellyfinServerSection`. Absent until the YouTube tab's
 one-time approval (`YouTubeConsent`): there is nothing to set up before
 then, and no off switch after it, since leaving the tab alone sends
 nothing.
 */

#if HYPNOS_YOUTUBE

import SwiftUI


import RAVEUI
struct YouTubeSettingsSection: View {
    @Bindable private var backend = YouTubeBackend.shared
    @State private var tokenDraft = ""
    @AppStorage(SponsorBlock.enabledKey, store: HypnosDefaults.store) private var sponsorBlockEnabled = false
    @AppStorage(SponsorBlock.serverKey, store: HypnosDefaults.store) private var sponsorBlockServer = ""
    @AppStorage(YouTubeQuality.defaultsKey, store: HypnosDefaults.store) private var quality: YouTubeQuality = .auto
    @State private var categoryModes: [SponsorBlockCategory: SponsorBlockCategory.Mode] =
        Dictionary(uniqueKeysWithValues: SponsorBlockCategory.allCases.map { ($0, $0.mode) })
    @State private var categoryColors: [SponsorBlockCategory: Color] =
        Dictionary(uniqueKeysWithValues: SponsorBlockCategory.allCases.map { ($0, SponsorBlockColors.color(for: $0)) })
    @State private var account = YouTubeAccount.shared
    @State private var codeSignIn = YouTubeTVSignIn.shared
    @State private var browser: YouTubeBrowserPurpose?
    @AppStorage(YouTubeConsent.defaultsKey, store: HypnosDefaults.store) private var consentGranted = false
    @State private var surround = YouTubeSurround.isEnabled
    @AppStorage(YouTubeAutoplay.key, store: HypnosDefaults.store) private var autoplayNext = true
    @State private var blocked = YouTubeBlockedChannels.shared
    @Bindable private var peerManager = PeerDeviceManager.shared
    @State private var syncingWith: String?
    @State private var syncMessage: String?
    @State private var transferReady = false

    var body: some View {
        if consentGranted {
            sections
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section {
            // The one row that is always there carries the sheet and the
            // check, so neither goes away when the account changes.
            LabeledContent("Account", value: accountStatus)
                .task { await account.refresh() }
                .youTubeBrowser($browser) {
                    Task {
                        await account.refresh()
                        #if !os(tvOS)
                        await refreshTransfer()
                        #endif
                    }
                }
            if account.isSignedIn == true {
                Button("Sign Out", role: .destructive) {
                    Task { await account.signOut() }
                }
            } else {
                #if os(tvOS)
                // The Apple TV's own web view froze on Google's page: it is signed in from a
                // paired device instead, below.
                #else
                Button("Sign In to YouTube…") { browser = .signIn }
                #endif
            }
        } header: {
            Text("YouTube Account")
        } footer: {
            #if os(tvOS)
            Text("The Apple TV's own browser can't sign in to Google reliably, so it signs in with a code below instead.")
            #else
            Text("Signing in adds your home page, subscriptions, Watch Later and history to the YouTube tab. They come from YouTube's own site, which keeps the account in this device's web storage; videos still play signed out. Signing out forgets it here; Google lists the session under your account's devices until you remove it there.")
            #endif
        }

        let offersReceive = YouTubeAccount.sessionTransferEnabled && !YouTubeReceiveSignIn.senders(in: peerManager.peers).isEmpty
        if offersReceive {
            Section {
                YouTubeReceiveSignIn()
            } header: {
                #if os(tvOS)
                Text("Sign In From a Paired Device")
                #else
                Text("Receive a Sign-In")
                #endif
            } footer: {
                Text(YouTubeReceiveSignIn.steps)
            }
        }

        #if os(tvOS)
        // Only the Apple TV: its web view can't sign in to Google, and the other platforms have a real
        // browser whose session stays on the device.
        Section {
            YouTubeCodeSignIn()
        } header: {
            Text("Sign In With a Code")
        } footer: {
            Text(YouTubeCodeSignIn.footer)
        }
        #endif

        #if !os(tvOS)
        if YouTubeAccount.sessionTransferEnabled, !peerManager.peers.isEmpty {
            Section {
                Button(transferReady ? "Sign In Again…" : "Sign In to Transfer…") { browser = .transferSignIn }
                if transferReady {
                    ForEach(peerManager.peers) { peer in
                        HStack {
                            Label(peer.name, systemImage: peer.platform.symbolName)
                            Spacer()
                            if syncingWith == peer.id {
                                ProgressView()
                            } else {
                                Button("Send To") { send(to: peer) }
                            }
                        }
                        .disabled(syncingWith != nil)
                    }
                }
                if let syncMessage {
                    Text(syncMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Transfer Sign-In")
            } footer: {
                Text("To sign in an Apple TV or another device: (1) on that device, open Settings → YouTube and turn on its \"Accept from…\" switch for this device; (2) press Sign In to Transfer here and sign in to YouTube; (3) press Send To next to that device. The session is handed over once and the receiving device owns it. A web-yt-dlp backend and its token set up on this device go with it. This device's own YouTube account isn't read or changed, and the session isn't kept here, because Google changes a session's tokens on every device that holds it.")
            }
            .task { await refreshTransfer() }
        }
        #endif

        Section {
            TextField("Backend (https://host/yt)", text: $backend.endpoint)
                .textFieldTapTarget()
                .textContentType(.URL)
                #if !os(macOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            SecureField(backend.hasToken ? "Token (saved)" : "Token", text: $tokenDraft)
                .textFieldTapTarget()
                .onSubmit(saveToken)
            if !tokenDraft.isEmpty {
                Button("Save Token", action: saveToken)
            } else if backend.hasToken {
                Button("Remove Token", role: .destructive) { backend.token = "" }
            }
            Toggle("Surround Sound", isOn: $surround)
                .onChange(of: surround) { _, on in YouTubeSurround.isEnabled = on }
            Toggle("Autoplay Next Video", isOn: $autoplayNext)
            #if os(tvOS)
            // tvOS: checkmarked rows, never a Picker (see TVSettingsView).
            ForEach(YouTubeQuality.allCases) { level in
                Button {
                    quality = level
                } label: {
                    HStack {
                        Text("Picture Quality: \(level.title)")
                        Spacer()
                        if level == quality { Image(systemName: "checkmark") }
                    }
                }
            }
            #else
            Picker("Picture Quality", selection: $quality) {
                ForEach(YouTubeQuality.allCases) { level in
                    Text(level.title).tag(level)
                }
            }
            #endif
        } header: {
            Text("YouTube")
        } footer: {
            Text("Videos play from YouTube directly on this device. Surround Sound switches a video to its 5.1 track where YouTube has one, a few seconds after it starts. Videos made for kids and live streams play on the device too. Autoplay Next Video starts YouTube's Up Next suggestion five seconds after a video ends, behind a card that cancels it. A web-yt-dlp backend is optional: it plays videos the device can't, such as age-restricted ones, and keeps your watch history. Picture Quality is what a video opens at, or the nearest below it the video has; the player's Quality menu lists each video's own. Auto takes the best the connection allows and lowers it if 3D can't keep up.")
        }

        if !blocked.channels.isEmpty {
            Section {
                ForEach(blocked.channels) { channel in
                    HStack {
                        Text(channel.name)
                        Spacer()
                        Button("Unhide") { blocked.unblock(channel) }
                    }
                }
            } header: {
                Text("Hidden Channels")
            } footer: {
                Text("Videos from these channels are left out of Home, Up Next and autoplay on this device. \"Don't Recommend Channel\" on a Home video tells YouTube too, which Unhide can't take back after its short Undo.")
            }
        }

        Section {
            Toggle("SponsorBlock", isOn: $sponsorBlockEnabled)
            if sponsorBlockEnabled {
                TextField("Server (\(SponsorBlock.defaultServer))", text: $sponsorBlockServer)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                ForEach(SponsorBlockCategory.allCases) { category in
                    Picker(category.displayName, selection: modeBinding(category)) {
                        ForEach(SponsorBlockCategory.Mode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    #if !os(tvOS)
                    // The skip button and its undo take this colour.
                    ColorPicker("\(category.shortName) Color", selection: colorBinding(category), supportsOpacity: false)
                    #endif
                }
                #if !os(tvOS)
                if SponsorBlockCategory.allCases.contains(where: SponsorBlockColors.isCustom) {
                    Button("Reset Colors") {
                        for category in SponsorBlockCategory.allCases {
                            SponsorBlockColors.reset(category)
                            categoryColors[category] = SponsorBlockColors.color(for: category)
                        }
                    }
                }
                #endif
            }
        } footer: {
            Text("Off until you turn it on: nothing is sent to SponsorBlock before then. Skips sponsor reads and other segments marked by the SponsorBlock community. Each lookup sends a short prefix of the video's hash to the server above, so it can't tell which video you're watching. On iPhone, iPad, Mac and Vision Pro the player's menu can also send a segment you timed yourself; that sends the video and a private id this device made, which SponsorBlock keeps with the submission.")
        }
    }

    private var accountStatus: String {
        #if os(tvOS)
        if codeSignIn.hasToken { return String(localized: "Signed in with a code") }
        #endif
        return account.isSignedIn == true ? String(localized: "Signed in") : String(localized: "Signed out")
    }

    private func colorBinding(_ category: SponsorBlockCategory) -> Binding<Color> {
        Binding(
            get: { categoryColors[category] ?? SponsorBlockColors.color(for: category) },
            set: { SponsorBlockColors.save($0, for: category); categoryColors[category] = $0 }
        )
    }

    private func modeBinding(_ category: SponsorBlockCategory) -> Binding<SponsorBlockCategory.Mode> {
        Binding(
            get: { categoryModes[category] ?? category.mode },
            set: { category.mode = $0; categoryModes[category] = $0 }
        )
    }

    #if !os(tvOS)
    private func send(to peer: PairedPeer) {
        syncingWith = peer.id
        syncMessage = nil
        Task {
            syncMessage = await peerManager.sendYouTubeSession(to: peer)
            await refreshTransfer()
            syncingWith = nil
        }
    }

    private func refreshTransfer() async {
        transferReady = await YouTubeAccount.exportTransferSession() != nil
    }
    #endif

    private func saveToken() {
        guard !tokenDraft.isEmpty else { return }
        backend.token = tokenDraft
        tokenDraft = ""
    }
}

#endif
