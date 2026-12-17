/*
 Hypnos - Apple TV: get a subtitle file the player doesn't have

 Presented over the player from the Subtitles menu's "Find Subtitles…". Two
 ways in, side by side: a search of SubDL for the title playing (a free API
 key in Settings → Subtitles), and a page served on the local network that a
 phone or Mac sends an SRT, WebVTT or ZIP to (address and QR code shown). Either
 hands a file to `SubtitleController.loadFile`, which shows it at once.
 */

#if os(tvOS)

import CoreImage.CIFilterBuiltins
import SwiftUI

struct TVSubtitleFinderView: View {
    @State var query: OnlineSubtitleQuery
    let season: Int?
    let episode: Int?
    /// Searches whichever way applies: the Jellyfin server's SubDL provider, else SubDL directly.
    let search: @MainActor (OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult]
    /// Brings a result in and shows it; returns an error message, or nil on success.
    let add: @MainActor (OnlineSubtitleResult, OnlineSubtitleQuery) async -> String?
    /// Says where a chosen subtitle ends up ("kept on your server for every device"), once known.
    let destination: @MainActor () -> String?
    /// Reads a file that arrived from a phone and shows it; returns an error message, or nil on success.
    let load: @MainActor (URL) async -> String?
    let close: @MainActor () -> Void

    @State private var results: [OnlineSubtitleResult] = []
    @State private var searching = false
    @State private var message: String?
    @State private var working: String?
    @State private var server = SubtitleUploadServer()

    private static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"),
        ("pt", "Portuguese"), ("nl", "Dutch"), ("sv", "Swedish"), ("pl", "Polish"), ("ru", "Russian"),
        ("tr", "Turkish"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            online.frame(maxWidth: .infinity, alignment: .topLeading)
            phone.frame(width: 640, alignment: .top)
        }
        .padding(60)
        .task {
            server.onFile = { data, name in receive(data, name: name) }
            server.start()
            await runSearch()
        }
        .onDisappear { server.stop() }
    }

    private var online: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Find Subtitles").font(.title2.bold())
            Text(query.isEpisode ? "\(query.title) · S\(query.season ?? 0) E\(query.episode ?? 0)" : query.title)
                .foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Button("Language: \(Self.languages.first { $0.code == query.language }?.name ?? query.language.uppercased())") {
                    let index = Self.languages.firstIndex { $0.code == query.language } ?? -1
                    query.language = Self.languages[(index + 1) % Self.languages.count].code
                    Task { await runSearch() }
                }
                Button("Search Again") { Task { await runSearch() } }
            }
            if let working { Label(working, systemImage: "arrow.down.circle") }
            if let message { Text(message).foregroundStyle(.orange) }
            if searching {
                ProgressView()
            } else if results.isEmpty, message == nil {
                Text("Nothing found. Try another language, or send a file from your phone.").foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(results) { result in
                        Button { Task { await pick(result) } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(result.release).lineLimit(2)
                                Text(detail(of: result)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            if let note = destination() { Text(note).font(.caption).foregroundStyle(.secondary) }
            Button("Close", action: close)
        }
    }

    private var phone: some View {
        VStack(spacing: 20) {
            Text("Send From a Phone or Mac").font(.title2.bold())
            if let address = server.address {
                if let image = Self.qr(address) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 360, height: 360).padding(20).background(.white, in: .rect(cornerRadius: 20))
                }
                Text(address).font(.callout.monospaced()).multilineTextAlignment(.center)
                Text("Open it on a device on the same network and choose an SRT, WebVTT or ZIP file.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let failure = server.failure {
                Text(failure).foregroundStyle(.orange)
            } else {
                ProgressView()
            }
        }
    }

    private func detail(of result: OnlineSubtitleResult) -> String {
        var parts = [result.language.uppercased()]
        if result.hearingImpaired { parts.append("SDH") }
        if let score = result.matchScore { parts.append("\(Int((score * 100).rounded()))% match") }
        if result.isFullSeason { parts.append("Season pack") }
        if let author = result.author, !author.isEmpty { parts.append(author) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func runSearch() async {
        searching = true
        message = nil
        results = []
        defer { searching = false }
        do {
            results = try await search(query)
        } catch {
            message = error.localizedDescription
        }
    }

    private func pick(_ result: OnlineSubtitleResult) async {
        working = String(localized: "Downloading…")
        message = nil
        defer { working = nil }
        if let error = await add(result, query) { message = error } else { close() }
    }

    private func receive(_ data: Data, name: String) {
        Task {
            do {
                let url = try SubtitleDownloads.write(data, named: name, season: season, episode: episode)
                if let error = await load(url) { message = error } else { close() }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

#endif
