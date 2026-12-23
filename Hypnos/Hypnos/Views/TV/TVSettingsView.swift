/*
 Hypnos - tvOS Settings tab

 A remote-friendly subset of `SettingsTabView`: servers, library source and
 cache — the things a TV-only install actually needs to configure.
 Deliberately leaves out everything that's either free-form-slider-shaped
 (display adjustments, slideshow tuning) or belongs to a feature that isn't
 on tvOS at all (spatial 3D, depth models, backup import/export — no Files
 app to pick a file from). See `Hypnos/CLAUDE.md` "tvOS".

 Laid out like the tvOS Settings app: a short top page of rows, each showing
 its current value and opening its own page. tvOS has no disclosure groups,
 and one long form buried the cache under every server's fields.

 Choices are full-width checkmarked rows, never a `Picker`. Its default
 style pushes a list that stalls on a blank page inside the tab bar (tvOS 27,
 "_UIReplicantView as a subview of UIHostingController.view"), and its menu
 style draws a pill sized to its label that the focus engine can't move
 past. For the same reason no row carries a trailing button: moving down the
 list only reaches controls that span it. `CacheSettingsSection`,
 `NextcloudSettingsSection` and `JellyfinServerSection` follow this on tvOS.
 */

#if os(tvOS)

import RAVEDeviceSetup
import RAVESupport
import RAVEUI
import RAVEConsole
import SwiftUI

enum TVSettingsPage: String, Hashable {
    case deviceSetup, pairedDevices, librarySource, jellyfin, stash, nextcloud, cache, developer, aiCaptions, onScreenText, subtitles, sleepTimer, equalizer, console
    #if HYPNOS_YOUTUBE
    case youtube
    #endif
}

/// Settings state that has to outlive the view. When the tab bar gains or
/// loses a tab (Library appears once Jellyfin is configured) tvOS rebuilds
/// the other tabs' content, and view `@State` goes with it: a pushed page
/// went blank with no way back (tvOS 27). Kept here, a rebuild lands back
/// on the same page — including Device Setup's result (kept in
/// `DeviceSetup`), whose payload is exactly what adds the Library tab.
@MainActor
@Observable
final class TVSettingsState {
    static let shared = TVSettingsState()

    var path: [TVSettingsPage] = [] {
        didSet {
            // The page's view can be rebuilt while it stays open, so it
            // stops listening when it leaves the path, not on disappear.
            if !path.contains(.deviceSetup) { DeviceSetup.shared.endReceiving() }
        }
    }

    private init() {
        // DEBUG-only, like `tvInitialTab`: `-UITestDefault
        // tvSettingsInitialPage=deviceSetup` opens that page, since the
        // simulator takes no remote presses.
        #if DEBUG
        if let raw = HypnosDefaults.store.string(forKey: "tvSettingsInitialPage"), let page = TVSettingsPage(rawValue: raw) {
            path = [page]
        }
        #endif
    }
}

struct TVSettingsView: View {
    private typealias Page = TVSettingsPage

    @Environment(AppModel.self) private var appModel
    @Bindable private var film = FilmSession.shared
    @Bindable private var jellyfin = JellyfinAuth.shared
    @Bindable private var state = TVSettingsState.shared
    @State private var cachePreset = CacheBudget.preset
    #if HYPNOS_YOUTUBE
    /// No YouTube page until the YouTube tab has been turned on once.
    @AppStorage(YouTubeConsent.defaultsKey, store: HypnosDefaults.store) private var youTubeOn = false
    #endif

    var body: some View {
        @Bindable var appModel = appModel
        NavigationStack(path: $state.path) {
            Form {
                // tvOS pins the bar's large title over a scrolled list; this scrolls with it.
                RAVEScreenHeading("Settings")
                Section {
                    row(.pairedDevices, "Paired Devices", systemImage: "hifispeaker.2",
                        value: PeerDeviceManager.shared.peers.isEmpty ? "" : "\(PeerDeviceManager.shared.peers.count)")
                    row(.deviceSetup, "Device Setup", systemImage: "qrcode", value: "")
                }
                Section {
                    row(.librarySource, "Library Source", systemImage: appModel.effectiveLibrarySource.symbolName,
                        value: appModel.effectiveLibrarySource.displayName)
                }
                Section("Servers") {
                    row(.jellyfin, "Jellyfin", systemImage: "film.stack", value: jellyfinStatus)
                    row(.stash, "Stash", systemImage: LibrarySource.stash.symbolName,
                        value: appModel.hasStashServer ? host(appModel.stashServerURL) : "Not set")
                    row(.nextcloud, "Nextcloud", systemImage: LibrarySource.nextcloud.symbolName,
                        value: appModel.hasNextcloudServer ? host(appModel.nextcloudServerURL) : "Not set")
                    #if HYPNOS_YOUTUBE
                    if youTubeOn {
                        row(.youtube, "YouTube", systemImage: "play.rectangle",
                            value: YouTubeBackend.shared.baseURL?.host ?? "No backend")
                    }
                    #endif
                }
                Section {
                    Toggle("Mute Videos on Open", isOn: $appModel.videoAutoplayMuted)
                    row(.subtitles, "Subtitles", systemImage: "textformat.size", value: "")
                    row(.aiCaptions, "AI Captions", systemImage: "captions.bubble", value: "")
                    row(.onScreenText, "On-Screen Text", systemImage: "text.viewfinder", value: "")
                    row(.sleepTimer, "Sleep Timer", systemImage: "moon.zzz", value: "")
                    row(.equalizer, "Equalizer", systemImage: "slider.vertical.3", value: AudioEQ.statusLabel)
                    row(.cache, "Cache", systemImage: "internaldrive", value: cachePreset.label)
                    row(.developer, "Developer", systemImage: "hammer", value: "")
                }
                Section {
                    RAVESupportCard(RAVESupportConfig(appName: "Convolution", appID: "com.illixion.hypnos"))
                }
            }
            .raveScreenTitle("Settings")
            .navigationDestination(for: Page.self) { page in
                if page == .deviceSetup {
                    // A QR code and instructions, not a list.
                    DeviceSetupReceiveView { state.path.removeAll() }
                } else if page == .aiCaptions {
                    AICaptionSettingsPage()
                } else if page == .onScreenText {
                    OnScreenTextSettingsPage()
                } else if page == .subtitles {
                    SubtitleSettingsPage()
                } else if page == .console {
                    // The app's log, reached from Developer (it was a tab of its own).
                    RAVEConsoleScreen()
                } else {
                    Form {
                        RAVEScreenHeading(title(for: page))
                        content(for: page)
                    }
                    .raveScreenTitle(title(for: page))
                }
            }
            // The preset isn't observable; pick up a change made on the
            // Cache page when coming back.
            .onAppear { cachePreset = CacheBudget.preset }
        }
    }

    private func row(_ page: Page, _ title: String, systemImage: String, value: String) -> some View {
        NavigationLink(value: page) {
            LabeledContent {
                Text(value)
            } label: {
                Label(title, systemImage: systemImage)
            }
        }
    }

    private var jellyfinStatus: String {
        if let user = jellyfin.session { return user.userName }
        return film.server.isEmpty ? String(localized: "Not set", comment: "Server address has not been set") : host(film.server)
    }

    private func host(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }

    private func title(for page: Page) -> String {
        switch page {
        case .deviceSetup: String(localized: "Device Setup", comment: "Settings page title")
        case .pairedDevices: String(localized: "Paired Devices", comment: "Settings page title")
        case .librarySource: String(localized: "Library Source", comment: "Settings page title")
        case .jellyfin: "Jellyfin"
        case .stash: "Stash"
        case .nextcloud: "Nextcloud"
        case .aiCaptions: String(localized: "AI Captions", comment: "Settings page title")
        case .onScreenText: String(localized: "On-Screen Text", comment: "Settings page title")
        case .subtitles: String(localized: "Subtitles", comment: "Settings page title")
        case .sleepTimer: String(localized: "Sleep Timer", comment: "Settings page title")
        case .equalizer: String(localized: "Equalizer", comment: "Settings page title")
        case .cache: String(localized: "Cache", comment: "Settings page title")
        case .developer: "Developer"
        case .console: "Console"
        #if HYPNOS_YOUTUBE
        case .youtube: "YouTube"
        #endif
        }
    }

    @ViewBuilder
    private func content(for page: Page) -> some View {
        switch page {
        case .deviceSetup: EmptyView()
        case .pairedDevices: PairedDevicesSection()
        case .librarySource: TVLibrarySourceSection { state.path.removeLast() }
        case .jellyfin: JellyfinServerSection()
        case .stash: StashServerSection()
        case .nextcloud: NextcloudSettingsSection()
        case .aiCaptions, .onScreenText, .subtitles, .console: EmptyView()
        case .sleepTimer: SleepTimerSettingsSections()
        case .equalizer: AudioEQSettingsSections()
        case .cache: CacheSettingsSection()
        case .developer: TVDeveloperSection()
        #if HYPNOS_YOUTUBE
        case .youtube: YouTubeSettingsSection()
        #endif
        }
    }
}

private struct TVDeveloperSection: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        @Bindable var appModel = appModel
        Section {
            NavigationLink(value: TVSettingsPage.console) {
                Label(String(localized: "Console", comment: "Settings row: the app's live log"), systemImage: "terminal")
            }
        } footer: {
            Text("The app's log messages as they arrive.")
        }
        Section {
            Toggle(isOn: $appModel.respectMemoryAlerts) {
                Text(verbatim: "Respect System Memory Alerts")
            }
        } footer: {
            Text(verbatim: "With memory alerts ignored, the app won't unload images when the system is short of memory.")
        }
    }
}

/// One checkmarked row per available source; choosing one goes back.
private struct TVLibrarySourceSection: View {
    @Environment(AppModel.self) private var appModel
    let onChoose: () -> Void

    var body: some View {
        Section {
            ForEach(appModel.availableLibrarySources, id: \.self) { source in
                Button {
                    appModel.librarySource = source
                    onChoose()
                } label: {
                    HStack {
                        Label(source.displayName, systemImage: source.symbolName)
                        Spacer()
                        if source == appModel.effectiveLibrarySource {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } footer: {
            Text("Local Files browses files placed in this app's Documents folder. Stash and Nextcloud appear once their server is set up.")
        }
    }
}

#endif
