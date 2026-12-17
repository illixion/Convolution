/*
 Hypnos - Asking before a whole file is downloaded

 Share and the offline Download button used to fetch a full video the
 moment they were pressed. Now each builds a `DownloadOffer`: the sheet
 states the full size, offers the qualities (highest first, preselected),
 warns when the device doesn't have the room, and only "Download" starts
 anything. Sizes are measured when the server says (an original file) and
 estimated from the bit rate when it has to be encoded for the choice.
 */

import SwiftUI

struct DownloadChoice: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var detail: String?
    /// Bytes to be fetched; nil when nothing can say.
    var bytes: Int64?
    /// `bytes` is a guess from a bit rate (an encode that hasn't run).
    var isEstimate = false
}

struct DownloadOffer: Identifiable {
    let id = UUID()
    /// What is being downloaded: a film's or a video's title.
    var title: String
    /// Why: "for watching offline", "to share".
    var purpose: String
    var startTitle: String = String(localized: "Download", comment: "Button that starts a download")
    /// A line under the choices (what a show or a share will do).
    var note: String?
    /// The qualities, highest first. Asked when the sheet opens, since the
    /// server has to be asked for the sizes.
    var loadChoices: @MainActor () async throws -> [DownloadChoice]
    var start: @MainActor (DownloadChoice) -> Void
}

extension DownloadChoice {
    static func sizeText(_ bytes: Int64?, estimate: Bool) -> String {
        guard let bytes, bytes > 0 else { return String(localized: "Size unknown", comment: "Download choice") }
        let text = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return estimate ? String(localized: "about \(text)", comment: "A download size that is an estimate; the argument is a size such as 1.2 GB") : text
    }

    /// Bytes for a video of `seconds` at `bitsPerSecond`.
    static func estimate(bitsPerSecond: Int, seconds: Double?) -> Int64? {
        guard let seconds, seconds > 0 else { return nil }
        return Int64(Double(bitsPerSecond) / 8 * seconds)
    }
}

#if !os(tvOS)

/// Free space the system would give an app, the figure Finder shows.
enum DeviceStorage {
    static var available: Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

struct DownloadOfferSheet: View {
    let offer: DownloadOffer
    let dismiss: () -> Void

    @State private var choices: [DownloadChoice] = []
    @State private var selection: String?
    @State private var phase: Phase = .loading

    private enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    private var selected: DownloadChoice? { choices.first { $0.id == selection } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch phase {
                    case .loading:
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Checking the size…")
                        }
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    case .ready:
                        ForEach(choices) { choice in
                            Button {
                                selection = choice.id
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(choice.title)
                                        if let detail = choice.detail {
                                            Text(detail).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 12)
                                    Text(DownloadChoice.sizeText(choice.bytes, estimate: choice.isEstimate))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    Image(systemName: selection == choice.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selection == choice.id ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selection == choice.id ? .isSelected : [])
                        }
                    }
                } header: {
                    Text("Quality")
                } footer: {
                    footer
                }
            }
            .navigationTitle(offer.title)
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: dismiss)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(offer.startTitle) {
                        guard let selected else { return }
                        dismiss()
                        offer.start(selected)
                    }
                    .disabled(selected == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
        .task {
            do {
                let loaded = try await offer.loadChoices()
                guard !loaded.isEmpty else { phase = .failed(String(localized: "Nothing to download.", comment: "Download offer")); return }
                choices = loaded
                selection = loaded.first?.id
                phase = .ready
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(offer.title) will be downloaded in full \(offer.purpose). Nothing is downloaded until you press \(offer.startTitle).",
                 comment: "Download offer; the arguments are a title, a reason such as 'for watching offline', and a button name")
            if let note = offer.note { Text(note) }
            if let bytes = selected?.bytes, let free = DeviceStorage.available, bytes > free {
                Label("There isn't enough free storage for this.", systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
        }
    }
}

extension View {
    /// Presents `offer` as a sheet while it is set.
    func downloadOffer(_ offer: Binding<DownloadOffer?>) -> some View {
        sheet(item: offer) { current in
            DownloadOfferSheet(offer: current) { offer.wrappedValue = nil }
                #if os(visionOS)
                .frame(minWidth: 480, minHeight: 360)
                #endif
        }
    }
}

#else

extension View {
    /// tvOS has no downloads and no sharing; nothing is ever offered.
    func downloadOffer(_ offer: Binding<DownloadOffer?>) -> some View { self }
}

#endif
