/*
 Hypnos - Settings → AI Features → AI 3D (visionOS)

 Everything about fake 3D's models in one place: which depth model each
 pipeline uses, installing and removing models (`DepthModelManagerSheet`,
 which used to sit under Developer although AI 3D can't run without it), the
 depth switches, and the pre-processed conversions on disk. Whether videos
 open in AI 3D by default is with the other defaults on the AI Features page.
 */

import RAVEMedia
import SwiftUI

struct AI3DSettingsPage: View {
    @Environment(AppModel.self) private var appModel
    @State private var depthModels = DepthModelManager.shared
    @State private var showDepthModelManager = false

    /// For the row that opens this page.
    @MainActor static var statusLabel: String {
        DepthModelManager.shared.installedNames.isEmpty ? String(localized: "No Model", comment: "Settings row value: no depth model is installed.") : ""
    }

    var body: some View {
        @Bindable var appModel = appModel
        SettingsPage("AI 3D") {
            // Real-time inference gates every frame (keep this fast), while
            // pre-process conversion can afford a slower, higher-quality model.
            Section {
                depthModelPicker("Real-Time Model", selection: $appModel.realtimeDepthModelName)
                depthModelPicker("Pre-Process Model", selection: $appModel.preprocessDepthModelName)
                Button {
                    showDepthModelManager = true
                } label: {
                    Label("Manage Depth Models", systemImage: "shippingbox")
                }
                if let downloading = DepthModelManager.variants.first(where: { depthModels.isDownloading($0) }) {
                    HStack(spacing: 12) {
                        ProgressView(value: depthModels.progress[downloading.name] ?? 0)
                        Text("Downloading \(downloading.displayName)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Depth Models")
            } footer: {
                Text("AI 3D needs a depth model (~19–50 MB, downloaded from Apple's Hugging Face repo). Real-Time is used for instant playback, so a fast model is best; Pre-Process converts in the background and can use a larger one. Videos already converted keep playing in 3D without a model.")
            }

            #if os(visionOS)
            Section {
                Toggle("Compute Assist for AI 3D Photos", isOn: Binding(
                    get: { PhotoWindowModel.usesComputeAssistSplats },
                    set: { HypnosDefaults.store.set($0, forKey: PhotoWindowModel.computeAssistSplatsKey) }))
            } footer: {
                Text("A paired computer running Vergence turns the picture into 3D Gaussians with Apple's SHARP model (a few seconds), for parallax much closer to RealityKit 3D's, with what's behind outlines filled in. It needs the SHARP model in the computer's models folder; without a computer that can, AI 3D is made on this device as before.")
            }

            Section {
                Toggle("AI 3D Plates", isOn: Binding(
                    get: { HypnosDefaults.store.bool(forKey: PhotoWindowModel.aiPlatesVisionKey) },
                    set: { HypnosDefaults.store.set($0, forKey: PhotoWindowModel.aiPlatesVisionKey) }))
            } footer: {
                Text("Experimental: AI 3D photos as separate depth layers with the background filled in behind each near outline, moving with your head, instead of the baked stereo pair. Applies to the next picture you open in AI 3D.")
            }
            #endif

            Section {
                InpaintModelRow()
            } header: {
                Text("Photo Background Fill")
            } footer: {
                Text("AI 3D photos show what is behind a near outline when you tilt your device or move your head. A small model (about 40 MB, downloaded from Hugging Face, big-lama under the Apache licence) paints that hidden background; without it a simpler fill is used. The model runs on the GPU while the device is on power and has memory to spare, and is released right after each photo.")
            }

            Section {
                Toggle("Stable Depth", isOn: $appModel.stableDepth)
            } footer: {
                Text("Real-Time 3D holds the room's depth steady when someone walks up to the camera, eases close-ups into the nearest depth instead of clipping them, and keeps depth edges on the picture's edges. Turn off to compare with the previous behavior.")
            }

            Section {
                DepthCacheSettingsView()
            } header: {
                Text("Converted Videos")
            }
        }
        .task { depthModels.importInboxIfNeeded() }
        .sheet(isPresented: $showDepthModelManager) {
            DepthModelManagerSheet()
                .environment(appModel)
        }
    }

    /// Role-model dropdown: "Automatic" (first installed) plus every installed
    /// model. A preference naming a since-deleted model is shown as missing so
    /// the picker doesn't render an empty selection.
    @ViewBuilder
    private func depthModelPicker(_ title: LocalizedStringKey, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            Text("Automatic").tag("")
            ForEach(depthModels.installedNames, id: \.self) { name in
                Text(DepthModelManager.displayName(for: name)).tag(name)
            }
            if !selection.wrappedValue.isEmpty, !depthModels.installedNames.contains(selection.wrappedValue) {
                Text("\(DepthModelManager.displayName(for: selection.wrappedValue)) (missing)", comment: "A chosen depth model that is no longer installed; the argument is its name.")
                    .tag(selection.wrappedValue)
            }
        }
        .pickerStyle(.menu)
    }
}


/// Download, or remove, the learned fill for AI 3D photo plates (`RAVEInpaintModel`).
private struct InpaintModelRow: View {
    @State private var installed = RAVEInpaintModel.isInstalled
    @State private var progress: Double?
    @State private var failed = false

    var body: some View {
        if let progress {
            HStack(spacing: 12) {
                ProgressView(value: progress)
                Text("Downloading…").font(.caption).foregroundStyle(.secondary)
            }
        } else if installed {
            Button(role: .destructive) {
                RAVEInpaintModel.delete()
                installed = false
            } label: {
                Label("Remove Fill Model", systemImage: "trash")
            }
        } else {
            Button {
                progress = 0
                failed = false
                Task {
                    do {
                        try await RAVEInpaintModel.install { value in Task { @MainActor in progress = value } }
                        installed = true
                    } catch {
                        failed = true
                    }
                    progress = nil
                }
            } label: {
                Label(failed ? "Download Failed, Try Again" : "Download Fill Model", systemImage: "arrow.down.circle")
            }
        }
    }
}
