/*
 Hypnos - Settings (visionOS, iOS, macOS)

 A short first page of rows, each showing its current value and opening a
 page of its own, the way tvOS's Settings (`TVSettingsView`) already worked:
 one long list had servers in the middle, nineteen unrelated rows under
 "Display", and test tools at the top level for everyone. Libraries and
 servers come first, then Device Setup, how things look and play, AI
 Features (every model-backed feature's defaults, Smart Activation and
 Compute Assistance), storage, and Developer last.

 macOS shows only what its own windows read: the library choice (its sidebar
 has no switch), servers, Device Setup, Cache and Backup.
 */

import RAVEMedia
import RAVESupport
import SwiftUI

/// Outcome of a "Apply & Test Connection" check, carrying whether it should
/// read as good news or bad — a failure (especially `ImageSourceError
/// .mediaAuthenticationFailed`) needs a visibly different treatment than a
/// plain success caption, or it's exactly as missable as the caption-only
/// result this replaced.
enum ConnectionTestOutcome {
    case success(String)
    case failure(String)

    var message: String {
        switch self {
        case .success(let message), .failure(let message):
            return message
        }
    }

    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

struct SettingsTabView: View {
    @Environment(AppModel.self) private var appModel
    @Bindable private var film = FilmSession.shared
    @Bindable private var jellyfin = JellyfinAuth.shared
    #if os(iOS)
    @AppStorage(HypnosWatchSync.enabledKey, store: HypnosDefaults.store) private var syncServerToWatch = false
    #endif
    #if HYPNOS_YOUTUBE
    /// No YouTube page until the YouTube tab has been turned on once.
    @AppStorage(YouTubeConsent.defaultsKey, store: HypnosDefaults.store) private var youTubeOn = false
    #endif
    /// Not observable; picked up again when coming back from the Cache page.
    @State private var cachePreset = CacheBudget.preset
    @Environment(MainWindowModel.self) private var windowModel: MainWindowModel?
    /// The pages pushed. Held here so a UI test can open one directly: XCUITest
    /// can't scroll a visionOS list, so a row below the fold is out of reach
    /// (DEBUG-only `-UITestDefault settingsInitialPage=sleepTimer`, like tvOS's).
    @State private var path: [Page] = {
        #if DEBUG
        if HypnosDefaults.store.string(forKey: "settingsInitialPage") == "sleepTimer" { return [.sleepTimer] }
        #endif
        return []
    }()

    enum Page: Hashable {
        case jellyfin, musicLibrary, stash, nextcloud, photoLibrary, localFiles, deviceSetup, pairedDevices
        case general, gallery, photos, videos, subtitles, slideshows, windowGroups, sleepTimer, equalizer
        case aiFeatures, ai3D, aiCaptions, onScreenText, smartActivation, compute
        case cache, backup, developer
        #if HYPNOS_YOUTUBE
        case youtube
        #endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Libraries & Servers") {
                    row(.jellyfin, "Jellyfin", systemImage: "film.stack", value: jellyfinStatus)
                    #if os(macOS)
                    row(.musicLibrary, "Music Library", systemImage: "music.note.house", value: musicLibraryStatus)
                    #endif
                    row(.stash, "Stash", systemImage: LibrarySource.stash.symbolName,
                        value: appModel.hasStashServer ? host(appModel.stashServerURL) : String(localized: "Not Set", comment: "Settings row value: no server configured."))
                    row(.nextcloud, "Nextcloud", systemImage: LibrarySource.nextcloud.symbolName,
                        value: appModel.hasNextcloudServer ? host(appModel.nextcloudServerURL) : String(localized: "Not Set", comment: "Settings row value: no server configured."))
                    row(.photoLibrary, "Photo Library", systemImage: LibrarySource.photos.symbolName,
                        value: PhotoLibrarySection.statusLabel)
                    row(.localFiles, "Local Files", systemImage: LibrarySource.local.symbolName)
                    #if HYPNOS_YOUTUBE
                    if youTubeOn {
                        row(.youtube, "YouTube", systemImage: "play.rectangle")
                    }
                    #endif
                }

                Section {
                    row(.pairedDevices, "Paired Devices", systemImage: "hifispeaker.2",
                        value: PeerDeviceManager.shared.peers.isEmpty
                            ? String(localized: "None", comment: "Settings row value: no paired devices")
                            : "\(PeerDeviceManager.shared.peers.count)")
                    row(.deviceSetup, "Device Setup", systemImage: "qrcode")
                } footer: {
                    Text("Pair devices for remote music control and direct handoff, or send your servers and sign-ins to another device.")
                }

                #if os(iOS)
                Section {
                    Toggle("Sync to Apple Watch", isOn: $syncServerToWatch)
                        .onChange(of: syncServerToWatch) { _, enabled in
                            if enabled {
                                HypnosWatchSync.shared.syncIfEnabled()
                            } else {
                                HypnosWatchSync.shared.clearConfiguration()
                            }
                        }
                    if syncServerToWatch {
                        Button("Sync Now") {
                            HypnosWatchSync.shared.syncIfEnabled()
                        }
                    }
                } header: {
                    Text("Apple Watch")
                } footer: {
                    Text("Sends your Stash and Jellyfin server addresses and credentials to your paired Apple Watch over WatchConnectivity. Off by default.")
                }
                #endif

                Section("Viewing") {
                    row(.general, "General", systemImage: "gearshape")
                    row(.gallery, "Gallery", systemImage: "square.grid.3x3")
                    row(.photos, "Photos", systemImage: "photo")
                    row(.videos, "Videos", systemImage: "play.rectangle.on.rectangle")
                    row(.slideshows, "Slideshows", systemImage: "play.square.stack")
                    row(.sleepTimer, "Sleep Timer", systemImage: "moon.zzz", value: sleepTimerStatus)
                        .accessibilityIdentifier(A11y.SleepTimerUI.settingsRow)
                    row(.equalizer, "Equalizer", systemImage: "slider.vertical.3", value: AudioEQ.statusLabel)
                    if PlatformCapabilities.supportsWindowManagement {
                        row(.windowGroups, "Window Groups", systemImage: "macwindow.on.rectangle",
                            value: appModel.savedWindowGroups.isEmpty ? "" : "\(appModel.savedWindowGroups.count)")
                    }
                }

                Section {
                    row(.aiFeatures, "AI Features", systemImage: "sparkles", value: aiFeaturesStatus)
                } footer: {
                    Text("AI 3D, Smooth Motion, AI Upscaling, AI HDR and AI Captions: their defaults, Smart Activation rules, and the models and computers behind them.")
                }

                Section {
                    row(.subtitles, "Subtitles", systemImage: "textformat.size")
                }

                Section {
                    row(.cache, "Cache", systemImage: "internaldrive", value: cachePreset.label)
                    row(.backup, "Backup", systemImage: "externaldrive")
                }

                Section {
                    row(.developer, "Developer", systemImage: "hammer")
                }

                Section {
                    RAVESupportCard(RAVESupportConfig(appName: "Convolution", appID: "com.illixion.hypnos"))
                }

                Section {
                    LabeledContent("Version", value: appVersionString)
                    Button("Show Welcome Screen Again") {
                        appModel.hasCompletedWelcome = false
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .moreTabBackButton()
            .navigationDestination(for: Page.self, destination: page)
            .onAppear { cachePreset = CacheBudget.preset }
            .onChange(of: windowModel?.requestedSettingsPage, initial: true) { _, requested in
                guard let requested else { return }
                path = [requested]
                windowModel?.requestedSettingsPage = nil
            }
        }
    }

    private var sleepTimerStatus: String {
        guard let end = SleepTimer.shared.endDate else { return "" }
        return String(localized: "Ends \(end.formatted(date: .omitted, time: .shortened))", comment: "Sleep timer status; the argument is a time of day.")
    }

    private func row(_ page: Page, _ title: LocalizedStringKey, systemImage: String, value: String = "") -> some View {
        NavigationLink(value: page) {
            LabeledContent {
                Text(value)
            } label: {
                Label(title, systemImage: systemImage)
            }
        }
    }

    @ViewBuilder
    private func page(_ page: Page) -> some View {
        switch page {
        case .jellyfin: SettingsPage("Jellyfin") { JellyfinServerSection() }
        case .musicLibrary: SettingsPage("Music Library") { MusicLibrarySettingsView() }
        case .stash: SettingsPage("Stash") { StashServerSection() }
        case .nextcloud: SettingsPage("Nextcloud") { NextcloudSettingsSection() }
        case .photoLibrary: SettingsPage("Photo Library") { PhotoLibrarySection() }
        case .localFiles: SettingsPage("Local Files") { LocalFilesSection() }
        #if HYPNOS_YOUTUBE
        case .youtube: SettingsPage("YouTube") { YouTubeSettingsSection() }
        #endif
        case .pairedDevices:
            PairedDevicesSettingsPage()
        case .deviceSetup:
            // Never shown on tvOS (`TVSettingsView`), which can't send.
            #if os(tvOS)
            DeviceSetupReceiveView()
            #else
            DeviceSetupSettingsPage()
            #endif
        case .general: GeneralSettingsPage()
        case .gallery: GallerySettingsPage()
        case .photos: PhotoSettingsPage()
        case .videos: VideoSettingsPage()
        case .subtitles: SubtitleSettingsPage()
        case .ai3D: AI3DSettingsPage()
        case .aiCaptions: AICaptionSettingsPage()
        case .onScreenText: OnScreenTextSettingsPage()
        case .aiFeatures, .smartActivation, .compute:
            // Never shown on tvOS (`TVSettingsView`), whose AI settings are AI Captions.
            #if os(tvOS)
            EmptyView()
            #else
            switch page {
            case .smartActivation: SmartActivationSettingsPage()
            case .compute:
                #if os(visionOS)
                ComputeAssistanceSettingsPage()
                #else
                EmptyView()
                #endif
            default: AIFeaturesSettingsPage()
            }
            #endif
        case .slideshows: SlideshowSettingsPage()
        case .sleepTimer: SleepTimerSettingsPage()
        case .equalizer: AudioEQSettingsPage()
        case .windowGroups: WindowGroupsSettingsPage()
        case .cache: SettingsPage("Cache") { CacheSettingsSection() }
        case .backup:
            #if os(tvOS)
            EmptyView()
            #else
            BackupSettingsPage()
            #endif
        case .developer: DeveloperSettingsPage()
        }
    }

    private var aiFeaturesStatus: String {
        #if os(tvOS)
        ""
        #else
        AIFeaturesSettingsPage.statusLabel
        #endif
    }

    private var jellyfinStatus: String {
        if let user = jellyfin.session { return user.userName }
        return film.server.isEmpty ? String(localized: "Not Set", comment: "Settings row value: no server configured.") : host(film.server)
    }

    private var musicLibraryStatus: String {
        if let root = LocalMusicLibraryManager.shared.rootURL {
            return root.lastPathComponent
        }
        return String(localized: "Not Set", comment: "Settings row value: no local music folder configured.")
    }

    private func host(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }

    private var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let commitHash = Bundle.main.infoDictionary?["CommitHash"] as? String
        if let commitHash, !commitHash.isEmpty, commitHash != "unknown" {
            return "\(version) (\(commitHash))"
        }
        return version
    }
}
