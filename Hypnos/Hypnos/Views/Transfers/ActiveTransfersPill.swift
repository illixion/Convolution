/*
 Hypnos - The persistent downloads control

 A capsule showing what is downloading (offline downloads, share files and
 YouTube downloads, all through `TransferCenter.rows`); it is there while
 anything runs or has failed, and a tap opens the list with Cancel and Try
 Again. Like the music mini player it is the same view with two homes:
 visionOS hangs it in the tab-bar ornament, above the tabs; iOS and macOS
 put it in a bar over the bottom of the window (`activeTransfersBar()`).
 tvOS has no downloads and no sharing.
 */

#if !os(tvOS)

import SwiftUI

struct ActiveTransfersPill: View {
    @State private var showsList = false
    private var center: TransferCenter { .shared }

    var body: some View {
        let rows = center.rows
        if !rows.isEmpty {
            Button { showsList = true } label: {
                HStack(spacing: 10) {
                    TransferRing(fraction: aggregate(rows), failed: rows.allSatisfy { if case .failed = $0.state { true } else { false } })
                    VStack(alignment: .leading, spacing: 1) {
                        Text(headline(rows)).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let detail = subheadline(rows) {
                            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassBackgroundEffectIfAvailable()
            .accessibilityIdentifier("transfers.pill")
            .accessibilityLabel(Text("Downloads"))
            .accessibilityValue(Text(headline(rows)))
            .popover(isPresented: $showsList) {
                // A popover takes the list's ideal height, which a List reports as almost nothing:
                // size it to its rows or only the first shows.
                ActiveTransfersList()
                    .frame(minWidth: 320, idealWidth: 380, minHeight: 120,
                           idealHeight: min(520, 70 + CGFloat(rows.count) * 92))
                    .presentationCompactAdaptation(.sheet)
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func aggregate(_ rows: [TransferRow]) -> Double? {
        let known = rows.compactMap(\.fraction)
        guard known.count == rows.count else { return rows.count == 1 ? nil : (known.isEmpty ? nil : known.reduce(0, +) / Double(rows.count)) }
        return known.reduce(0, +) / Double(known.count)
    }

    private func headline(_ rows: [TransferRow]) -> String {
        if rows.count == 1 { return rows[0].title }
        return String(localized: "\(rows.count) downloads", comment: "Downloads capsule; the argument is how many")
    }

    private func subheadline(_ rows: [TransferRow]) -> String? {
        if case .failed(let message) = rows[0].state { return message }
        if rows.count == 1 {
            if let fraction = rows[0].fraction { return "\(Int(fraction * 100))%" }
            return rows[0].detail
        }
        return rows.first(where: { $0.state == .running })?.title
    }
}

private extension View {
    /// Glass on visionOS (the ornament already is glass, so this adds a
    /// plate); a material elsewhere.
    @ViewBuilder
    func glassBackgroundEffectIfAvailable() -> some View {
        #if os(visionOS)
        glassBackgroundEffect(in: .capsule)
        #else
        background(.regularMaterial, in: .capsule)
            .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        #endif
    }
}

/// A ring that fills as the download goes; a spinner while the size is unknown.
struct TransferRing: View {
    var fraction: Double?
    var failed = false

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: 3)
            if failed {
                Image(systemName: "exclamationmark").font(.caption.weight(.bold)).foregroundStyle(.orange)
            } else if let fraction {
                Circle()
                    .trim(from: 0, to: max(0.03, fraction))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold))
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width: 24, height: 24)
    }
}

struct ActiveTransfersList: View {
    private var center: TransferCenter { .shared }

    var body: some View {
        let rows = center.rows
        NavigationStack {
            List {
                ForEach(rows) { row in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.title).font(.body.weight(.medium)).lineLimit(2)
                            switch row.state {
                            case .failed(let message):
                                Text(message).font(.caption).foregroundStyle(.orange)
                            case .waiting:
                                Text("Waiting").font(.caption).foregroundStyle(.secondary)
                            case .running:
                                if let fraction = row.fraction {
                                    ProgressView(value: fraction)
                                } else {
                                    ProgressView().progressViewStyle(.linear)
                                }
                                if let detail = row.detail {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                        if let retry = row.retry, case .failed = row.state {
                            Button("Try Again", systemImage: "arrow.clockwise", action: retry)
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        Button("Cancel", systemImage: "xmark.circle.fill") { row.cancel() }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if rows.isEmpty {
                    ContentUnavailableView("No Active Downloads", systemImage: "arrow.down.circle")
                }
            }
            .navigationTitle("Downloads")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }
}

#if !os(visionOS)
extension View {
    /// The downloads capsule over the bottom of the window (iOS, macOS).
    func activeTransfersBar() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            ActiveTransfersPill()
                .padding(.bottom, 8)
                .animation(.smooth(duration: 0.25), value: TransferCenter.shared.rows.map(\.id))
        }
    }
}
#endif

#else

import SwiftUI

extension View {
    /// tvOS has no downloads and no sharing.
    func activeTransfersBar() -> some View { self }
}

#endif
