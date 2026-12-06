/*
 Hypnos - Settings: Local Music Library folder, naming/directory templates,
 album art export (`cover.jpg`), and backend source selector.
 */

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct MusicLibrarySettingsView: View {
    @State private var manager = LocalMusicLibraryManager.shared
    @State private var musicService = MusicService.shared
    @State private var config = LocalMusicLibraryManager.shared.organizationConfig
    @State private var confirmingReorganize = false

    var body: some View {
        Form {
            if musicService.hasLocal && musicService.hasJellyfin {
                Section("Active Music Source") {
                    Picker("Source", selection: Binding(
                        get: { musicService.preferredChoice },
                        set: { musicService.setPreferredChoice($0) }
                    )) {
                        ForEach(MusicBackendChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section("Local Library Folder") {
                if let root = manager.rootURL {
                    LabeledContent("Location", value: root.path)
                    if let stats = manager.stats {
                        LabeledContent("Catalog", value: "\(stats.tracks) songs · \(stats.albums) albums · \(stats.artists) artists · \(stats.playlists) playlists")
                    }
                    #if os(macOS)
                    HStack {
                        Button("Change Folder…") { pickLibraryFolder() }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([root])
                        }
                        Spacer()
                        Button("Remove", role: .destructive) { manager.clearLibraryRoot() }
                    }
                    #endif
                    HStack {
                        Button("Scan Library Now") { Task { await manager.scanNow() } }
                            .disabled(manager.isBusy)
                        Button("Export Missing Album Art") { Task { await manager.exportMissingArtworkNow() } }
                            .disabled(manager.isBusy)
                    }
                    if let status = manager.statusMessage {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    #if os(macOS)
                    Button("Choose Music Library Folder…") { pickLibraryFolder() }
                        .buttonStyle(.borderedProminent)
                    #else
                    Text("Local music library management is configured on macOS.")
                        .foregroundStyle(.secondary)
                    #endif
                }
            }

            Section("Naming & Directory Organization") {
                Picker("Folder Preset", selection: $config.folderTemplate) {
                    ForEach(MusicOrganizationConfig.folderPresets, id: \.template) { preset in
                        Text(preset.name).tag(preset.template)
                    }
                    if !MusicOrganizationConfig.folderPresets.contains(where: { $0.template == config.folderTemplate }) {
                        Text("Custom").tag(config.folderTemplate)
                    }
                }
                TextField("Folder Template", text: $config.folderTemplate)
                    .font(.body.monospaced())

                Picker("File Preset", selection: $config.fileTemplate) {
                    ForEach(MusicOrganizationConfig.filePresets, id: \.template) { preset in
                        Text(preset.name).tag(preset.template)
                    }
                    if !MusicOrganizationConfig.filePresets.contains(where: { $0.template == config.fileTemplate }) {
                        Text("Custom").tag(config.fileTemplate)
                    }
                }
                TextField("File Template", text: $config.fileTemplate)
                    .font(.body.monospaced())

                Toggle("Group compilations under Compilations/", isOn: $config.groupCompilations)

                Picker("Default Import Mode", selection: $config.importMode) {
                    ForEach(MusicImportMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Toggle("Skip duplicate tracks during import", isOn: $config.skipDuplicates)
            }

            Section("Live Path Preview") {
                ForEach(MusicOrganizationTemplate.samplePreviews(config: config), id: \.label) { sample in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sample.label).font(.caption).foregroundStyle(.secondary)
                        Text(sample.path).font(.caption.monospaced())
                    }
                }
            }

            Section("Album Art Export") {
                Toggle("Save album art in album folder", isOn: $config.exportAlbumArt)
                if config.exportAlbumArt {
                    TextField("Filename (e.g. cover.jpg)", text: $config.albumArtFilename)
                        .font(.body.monospaced())
                    #if !os(tvOS)
                    HStack {
                        Text("JPEG Quality")
                        Slider(value: $config.artworkJPEGQuality, in: 0.6...1.0, step: 0.05)
                        Text("\(Int(config.artworkJPEGQuality * 100))%").monospacedDigit()
                    }
                    #endif
                }
            }

            if manager.isConfigured {
                Section {
                    Button("Reorganize Library Files to Match Template…") {
                        confirmingReorganize = true
                    }
                    .disabled(manager.isBusy)
                } footer: {
                    Text("Moves managed tracks in your library folder to match the current folder and filename templates while preserving playlists, ratings, and play counts.")
                }
            }

            Section("Available Tokens") {
                ForEach(MusicOrganizationConfig.availableTokens, id: \.token) { entry in
                    LabeledContent(entry.token, value: entry.meaning)
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: config) { _, newConfig in
            manager.organizationConfig = newConfig
        }
        .confirmationDialog("Reorganize all managed music files?", isPresented: $confirmingReorganize, titleVisibility: .visible) {
            Button("Reorganize Files") { Task { await manager.reorganizeNow() } }
        } message: {
            Text("Files will be moved to match your current naming templates. Playlists and user data stay intact.")
        }
    }

    #if os(macOS)
    private func pickLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Music Library"
        if panel.runModal() == .OK, let url = panel.url {
            manager.setLibraryRoot(url)
        }
    }
    #endif
}
