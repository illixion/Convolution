/*
 Hypnos - Settings → Developer (visionOS, iOS)

 Diagnostics and the measurement tools: the console, memory behavior, the
 GPU memory monitor, what the galleries have loaded, and the probes and
 spikes that used to sit at the top level of Settings for everyone.
 */

import RAVEConsole
import SwiftUI

struct DeveloperSettingsPage: View {
    @Environment(AppModel.self) private var appModel
    @Environment(MainWindowModel.self) private var windowModel
    @OpenWindowProxy private var openWindow

    var body: some View {
        @Bindable var appModel = appModel
        SettingsPage("Developer") {
            Section {
                NavigationLink {
                    // Pushed onto Settings' own stack: RAVEConsoleScreen brings a
                    // NavigationStack of its own, and nesting that inside this one
                    // made the row do nothing and then wedge the whole tab.
                    RAVEConsoleView(onPopOut: { openWindow(id: HypnosSceneID.console) })
                        .navigationTitle(String(localized: "Console", comment: "Settings page: the app's live log"))
                } label: {
                    Label(String(localized: "Console", comment: "Settings row: the app's live log"), systemImage: "apple.terminal")
                }
            } footer: {
                Text("The app's log messages as they arrive. It used to be a tab of its own.")
            }

            Section {
                Toggle("Respect System Memory Alerts", isOn: $appModel.respectMemoryAlerts)
            } footer: {
                Text("When disabled, the app will not unload images or downscale windows in response to system memory pressure.")
            }

            Section {
                Toggle("Lossy Texture Compression", isOn: $appModel.useLossyTextureCompression)
            } footer: {
                Text("Reduces GPU memory for supported photo-viewer textures with a slight loss in quality. Applies when a photo loads.")
            }

            Section {
                Button {
                    openWindow(id: HypnosSceneID.gpuMemory)
                } label: {
                    Label("Open GPU Memory Monitor", systemImage: "memorychip")
                }
                LabeledContent("Images Loaded", value: "\(appModel.galleryImages.count)")
                LabeledContent("Videos Loaded", value: "\(appModel.galleryVideos.count)")
            }

            #if HYPNOS_GEN3D
            Gen3DSettingsSection()
            #endif

            #if HYPNOS_PRIVATE_API && os(visionOS)
            PrivateSpatial3DTuningSection()
            #elseif HYPNOS_PRIVATE_API && os(iOS)
            PrivateSpatial3DiOSProbeSection()
            #endif

            // On-device numbers for the lookahead realtime fake-3D design
            // (model budget, live refinement cost, decode-ahead depth).
            if PlatformCapabilities.supportsStereoVideo {
                DepthPipelineSpikeSection()
            }

            // Films with their Atmos objects as RealityKit spatial sources.
            FilmPlayerSection()
            #if os(visionOS)
            // Can app audio be anchored to a window instead?
            SpatialAudioProbeSection()
            #endif
        }
    }
}
