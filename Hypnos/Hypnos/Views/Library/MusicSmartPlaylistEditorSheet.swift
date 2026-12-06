/*
 Hypnos - Smart Playlist rule editor sheet (for local music libraries).
 */

import SwiftUI

struct MusicSmartPlaylistEditorSheet: View {
    var existingID: String? = nil
    var existingName: String = ""
    var existingSpec: MusicSmartPlaylistSpec = .default
    var onSaved: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var spec: MusicSmartPlaylistSpec
    @State private var limitEnabled: Bool
    @State private var limitCount: Int
    @State private var previewCount: Int?
    @State private var isSaving = false
    @State private var error: String?

    init(
        existingID: String? = nil,
        existingName: String = "",
        existingSpec: MusicSmartPlaylistSpec = .default,
        onSaved: ((String) -> Void)? = nil
    ) {
        self.existingID = existingID
        self.existingName = existingName
        self.existingSpec = existingSpec
        self.onSaved = onSaved
        _name = State(initialValue: existingName)
        _spec = State(initialValue: existingSpec)
        _limitEnabled = State(initialValue: existingSpec.limit != nil)
        _limitCount = State(initialValue: existingSpec.limit ?? 50)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Playlist") {
                    TextField("Smart Playlist Name", text: $name)
                    if existingID == nil {
                        Menu("Start from Preset…") {
                            ForEach(MusicSmartPlaylistSpec.presets, id: \.name) { preset in
                                Button(preset.name) {
                                    if name.trimmingCharacters(in: .whitespaces).isEmpty { name = preset.name }
                                    spec = preset.spec
                                    limitEnabled = preset.spec.limit != nil
                                    limitCount = preset.spec.limit ?? 50
                                }
                            }
                        }
                    }
                }

                Section {
                    Picker("Match", selection: $spec.matchAll) {
                        Text("All of the following rules").tag(true)
                        Text("Any of the following rules").tag(false)
                    }
                    ForEach($spec.rules) { $rule in
                        ruleRow($rule)
                    }
                    .onDelete { offsets in
                        spec.rules.remove(atOffsets: offsets)
                    }
                    Button("Add Rule", systemImage: "plus.circle") {
                        spec.rules.append(MusicSmartRule())
                    }
                } header: {
                    Text("Rules")
                }

                Section("Limit & Order") {
                    Toggle("Limit number of songs", isOn: $limitEnabled)
                    if limitEnabled {
                        #if os(tvOS)
                        Picker("Max songs", selection: $limitCount) {
                            ForEach([25, 50, 100, 200, 500], id: \.self) { count in
                                Text("\(count)").tag(count)
                            }
                        }
                        #else
                        Stepper("Max songs: \(limitCount)", value: $limitCount, in: 5...500, step: 5)
                        #endif
                    }
                    Picker("Sort By", selection: $spec.sortBy) {
                        ForEach([MusicSort.dateAdded, .plays, .lastPlayed, .title, .artist, .album, .year, .random]) { sort in
                            Text(sort.title).tag(sort)
                        }
                    }
                    if spec.sortBy.hasDirection {
                        Picker("Direction", selection: $spec.sortDescending) {
                            Text("Descending").tag(true)
                            Text("Ascending").tag(false)
                        }
                    }
                }

                if let previewCount {
                    Section {
                        LabeledContent("Matching Songs", value: "\(previewCount)")
                    }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(existingID == nil ? "New Smart Playlist" : "Edit Smart Playlist")
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
            .task(id: effectiveSpec) {
                guard let backend = MusicService.shared.current else { return }
                previewCount = (try? await backend.previewSmartPlaylist(spec: effectiveSpec))?.count
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 500)
        #endif
    }

    private var effectiveSpec: MusicSmartPlaylistSpec {
        var copy = spec
        copy.limit = limitEnabled ? limitCount : nil
        return copy
    }

    @ViewBuilder
    private func ruleRow(_ rule: Binding<MusicSmartRule>) -> some View {
        HStack(spacing: 8) {
            Picker("Field", selection: rule.field) {
                ForEach(MusicSmartRuleField.allCases) { field in
                    Text(field.title).tag(field)
                }
            }
            .labelsHidden()
            .onChange(of: rule.wrappedValue.field) { _, newField in
                if !newField.availableOperators.contains(rule.wrappedValue.op) {
                    rule.wrappedValue.op = newField.defaultOperator
                }
            }

            Picker("Operator", selection: rule.op) {
                ForEach(rule.wrappedValue.field.availableOperators) { op in
                    Text(op.title).tag(op)
                }
            }
            .labelsHidden()

            if !rule.wrappedValue.field.isBoolean {
                TextField(rule.wrappedValue.field.isNumeric ? "Number" : "Value", text: rule.value)
                    #if !os(tvOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
            }

            if spec.rules.count > 1 {
                Button(role: .destructive) {
                    spec.rules.removeAll { $0.id == rule.wrappedValue.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func save() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let backend = MusicService.shared.current else { return }
        isSaving = true; defer { isSaving = false }
        do {
            let id: String
            if let existingID {
                try await backend.updateSmartPlaylist(id: existingID, name: trimmed, spec: effectiveSpec)
                id = existingID
            } else {
                id = try await backend.createSmartPlaylist(name: trimmed, spec: effectiveSpec)
            }
            MusicCatalog.shared.invalidate { $0.playlistID == id || $0.section == .playlists }
            onSaved?(id)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
