/*
 Hypnos - macOS Music Import Sheet: stage files/folders, configure naming & directory
 templates, preview destination paths + artwork + duplicates, and import into the library.
 */

#if os(macOS)
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MusicImportSheet: View {
    var initialURLs: [URL] = []
    var onCompleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var manager = LocalMusicLibraryManager.shared
    @State private var config = LocalMusicLibraryManager.shared.organizationConfig
    @State private var plan: [MusicImportPlanItem] = []
    @State private var isScanning = false
    @State private var isImporting = false
    @State private var progressCurrent = 0
    @State private var progressTotal = 0
    @State private var progressLabel = ""
    @State private var summary: MusicImportSummary?
    @State private var showsTemplateEditor = false

    private var selectedCount: Int { plan.filter(\.include).count }
    private var duplicateCount: Int { plan.filter(\.isDuplicate).count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if manager.rootURL == nil {
                    ContentUnavailableView {
                        Label("Choose a Music Library Folder", systemImage: "folder.badge.plus")
                    } description: {
                        Text("Pick the folder where your organized music library and cover.jpg files will live.")
                    } actions: {
                        Button("Choose Library Folder…") { pickLibraryFolder() }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    topControls
                    Divider()
                    mainContent
                    Divider()
                    footerBar
                }
            }
            .navigationTitle("Import Music")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(isImporting)
                }
            }
            .task {
                if !initialURLs.isEmpty, manager.rootURL != nil {
                    await scanURLs(initialURLs)
                }
            }
        }
        .frame(minWidth: 780, minHeight: 540)
    }

    private var topControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button("Add Files or Folders…", systemImage: "plus.circle.fill") {
                    pickAudioInputs()
                }
                .disabled(isScanning || isImporting)

                Picker("Mode", selection: $config.importMode) {
                    ForEach(MusicImportMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 230)

                Toggle("Skip duplicates", isOn: $config.skipDuplicates)
                    .onChange(of: config.skipDuplicates) { _, skip in
                        plan = plan.map { item in
                            var copy = item
                            if copy.isDuplicate { copy.include = !skip }
                            return copy
                        }
                    }

                Toggle("Save \(MusicOrganizationTemplate.sanitizedArtworkFilename(config.albumArtFilename))", isOn: $config.exportAlbumArt)

                Spacer()

                Button(showsTemplateEditor ? "Hide Naming Rules" : "Naming Rules…") {
                    withAnimation(.snappy) { showsTemplateEditor.toggle() }
                }
            }

            if showsTemplateEditor {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        LabeledContent("Folder Template") {
                            TextField("{AlbumArtist}/{Album}", text: $config.folderTemplate)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 240)
                        }
                        LabeledContent("File Template") {
                            TextField("{DiscPrefix}{Track2} {Title}", text: $config.fileTemplate)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 240)
                        }
                        Toggle("Group Compilations", isOn: $config.groupCompilations)
                    }
                    HStack(spacing: 12) {
                        LabeledContent("Album Art File") {
                            TextField("cover.jpg", text: $config.albumArtFilename)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 140)
                        }
                        Text("Tokens: {AlbumArtist}, {Artist}, {Album}, {Year}, {Disc}, {DiscPrefix}, {Track2}, {Title}, {Genre}")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: config) { _, newConfig in
                    manager.organizationConfig = newConfig
                    plan = LocalMusicImporter.refreshPlanPaths(plan, config: newConfig)
                }
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var mainContent: some View {
        if isScanning {
            VStack(spacing: 12) {
                ProgressView(value: progressTotal > 0 ? Double(progressCurrent) / Double(progressTotal) : nil)
                    .frame(maxWidth: 320)
                Text(progressTotal > 0 ? "Reading metadata (\(progressCurrent) of \(progressTotal))…" : "Scanning files…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let summary {
            VStack(spacing: 16) {
                Image(systemName: summary.failed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(summary.failed.isEmpty ? .green : .orange)
                Text("Import Complete")
                    .font(.title2.bold())
                Text("\(summary.imported) imported · \(summary.skippedDuplicates) duplicates skipped · \(summary.failed.count) failed")
                    .foregroundStyle(.secondary)
                if !summary.failed.isEmpty {
                    List(summary.failed, id: \.filename) { err in
                        HStack {
                            Text(err.filename).fontWeight(.medium)
                            Spacer()
                            Text(err.reason).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxHeight: 200)
                }
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if plan.isEmpty {
            ContentUnavailableView {
                Label("No Audio Files Selected", systemImage: "music.note.list")
            } description: {
                Text("Click “Add Files or Folders…” or drop music folders onto the library to preview their organized paths.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach($plan) { $item in
                    HStack(spacing: 12) {
                        Toggle("", isOn: $item.include)
                            .labelsHidden()
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.scanned.title).fontWeight(.medium)
                                if item.isDuplicate {
                                    Text("Duplicate")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.orange.opacity(0.2), in: Capsule())
                                        .foregroundStyle(.orange)
                                }
                                if item.scanned.hasArtwork {
                                    Image(systemName: "photo")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .help("Artwork available for \(config.albumArtFilename)")
                                }
                            }
                            Text("\(item.scanned.albumArtist) — \(item.scanned.album)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text("→ \(item.proposedRelativePath)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.tint)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(item.scanned.container.uppercased())
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            if isImporting {
                ProgressView(value: progressTotal > 0 ? Double(progressCurrent) / Double(progressTotal) : nil)
                    .frame(width: 220)
                Text("Importing \(progressLabel) (\(progressCurrent)/\(progressTotal))…")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !plan.isEmpty {
                Text("\(selectedCount) of \(plan.count) selected\(duplicateCount > 0 ? " · \(duplicateCount) duplicate\(duplicateCount == 1 ? "" : "s")" : "")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if summary == nil {
                Button("Import \(selectedCount) Song\(selectedCount == 1 ? "" : "s")") {
                    Task { await runImport() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || isScanning || isImporting)
            }
        }
        .padding(16)
    }

    private func pickLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose Library Folder"
        if panel.runModal() == .OK, let url = panel.url {
            manager.setLibraryRoot(url)
        }
    }

    private func pickAudioInputs() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .folder]
        panel.prompt = "Add to Import"
        if panel.runModal() == .OK {
            Task { await scanURLs(panel.urls) }
        }
    }

    private func scanURLs(_ urls: [URL]) async {
        guard let root = manager.rootURL, let store = manager.store else { return }
        isScanning = true
        summary = nil
        progressCurrent = 0
        progressTotal = 0
        let scanned = await LocalMusicImporter.planImport(urls: urls, rootURL: root, config: config, store: store) { cur, tot in
            Task { @MainActor in
                progressCurrent = cur
                progressTotal = tot
            }
        }
        let existingSources = Set(plan.map(\.sourceURL))
        let fresh = scanned.filter { !existingSources.contains($0.sourceURL) }
        plan.append(contentsOf: fresh)
        isScanning = false
    }

    private func runImport() async {
        guard let root = manager.rootURL, let store = manager.store else { return }
        manager.organizationConfig = config
        isImporting = true
        progressCurrent = 0
        progressTotal = selectedCount
        let result = await LocalMusicImporter.executeImport(plan: plan, rootURL: root, config: config, store: store) { cur, tot, label in
            Task { @MainActor in
                progressCurrent = cur
                progressTotal = tot
                progressLabel = label
            }
        }
        isImporting = false
        summary = result
        await manager.refreshStats()
        MusicService.shared.notifyChanged()
        onCompleted?()
    }
}
#endif
