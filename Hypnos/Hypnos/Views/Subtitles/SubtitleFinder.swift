/*
 Hypnos - find a subtitle file online

 "Find Subtitles…" in every player's Subtitles menu, on every platform. It searches
 SubDL for the title playing with the viewer's free key (Settings → Subtitles). With no
 key it says what to do: sign up at subdl.com, copy the key, paste it in there and then.
 A chosen result is brought in by the owner's `add` (the file goes to
 `SubtitleController.loadFile`). Apple TV adds a page a phone can send a file to
 (`TVSubtitleFinderView`) and passes its own `add`, which can keep the file on the
 Jellyfin server.
 */

import Foundation
import SwiftUI

@MainActor
@Observable
final class SubtitleFinderModel {
    var query: OnlineSubtitleQuery
    private(set) var results: [OnlineSubtitleResult] = []
    private(set) var searching = false
    /// No SubDL key is set, so the search can't run: the view shows how to get one.
    private(set) var needsKey = false
    var message: String?
    var working: String?
    /// Shown under the results: where a chosen subtitle ends up, once known.
    private let note: @MainActor () -> String?

    typealias Search = @MainActor (OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult]
    typealias Add = @MainActor (OnlineSubtitleResult, OnlineSubtitleQuery) async -> String?

    private let search: Search
    private let add: Add
    private let close: @MainActor () -> Void

    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"),
        ("pt", "Portuguese"), ("nl", "Dutch"), ("sv", "Swedish"), ("pl", "Polish"), ("ru", "Russian"),
        ("tr", "Turkish"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"),
    ]

    init(query: OnlineSubtitleQuery,
         search: @escaping Search,
         add: @escaping Add,
         note: @escaping @MainActor () -> String? = { nil },
         close: @escaping @MainActor () -> Void) {
        self.query = query
        self.search = search
        self.add = add
        self.note = note
        self.close = close
    }

    var languageName: String {
        Self.languages.first { $0.code == query.language }?.name ?? query.language.uppercased()
    }

    var noteText: String? { note() }

    var queryLine: String {
        query.isEpisode ? "\(query.title) · S\(query.season ?? 0) E\(query.episode ?? 0)" : query.title
    }

    func cycleLanguage() async {
        let index = Self.languages.firstIndex { $0.code == query.language } ?? -1
        query.language = Self.languages[(index + 1) % Self.languages.count].code
        await runSearch()
    }

    func runSearch() async {
        searching = true
        message = nil
        needsKey = false
        results = []
        defer { searching = false }
        guard !query.title.isEmpty || query.fileName?.isEmpty == false else {
            message = String(localized: "There is no title to search for. Choose a file instead.")
            return
        }
        do {
            results = try await search(query)
        } catch let error as OnlineSubtitleError {
            if case .noKey = error { needsKey = true } else { message = error.localizedDescription }
        } catch {
            message = error.localizedDescription
        }
    }

    func pick(_ result: OnlineSubtitleResult) async {
        working = String(localized: "Downloading…")
        message = nil
        defer { working = nil }
        if let error = await add(result, query) { message = error } else { dismiss() }
    }

    func dismiss() { close() }
}

extension SubtitleController {
    /// The finder for this video: SubDL with this device's key, the chosen file shown here.
    @MainActor
    func onlineFinder(close: @escaping @MainActor () -> Void) -> SubtitleFinderModel {
        let language = SubtitlePreference.languageCode ?? Locale.current.language.languageCode?.identifier ?? "en"
        var query = onlineQuery ?? OnlineSubtitleQuery(title: "", language: language)
        query.language = language
        return SubtitleFinderModel(query: query,
                                   search: { try await OnlineSubtitleSearch.search($0) },
                                   add: { [weak self] result, query in
                                       guard let self else { return nil }
                                       do {
                                           let url = try await OnlineSubtitleSearch.download(result, for: query)
                                           await self.loadFile(at: url)
                                           return self.fileError
                                       } catch {
                                           return error.localizedDescription
                                       }
                                   },
                                   close: close)
    }
}

extension OnlineSubtitleQuery {
    /// From a video the player plays: its title and, when it has one, its file name (the best match).
    init(video: GalleryVideo) {
        self.init(title: video.title ?? video.fileName ?? "", language: "en")
        fileName = video.fileName
    }

    /// From a Library item: an episode searches as "Series S02E20" (its own title is the episode's name,
    /// which SubDL can't place), a film as "Title Year".
    init(item: LibraryItem, language: String = "en") {
        self.init(title: item.kind == .episode ? item.seriesName ?? item.title : item.title,
                  year: item.kind == .movie ? item.year : nil,
                  season: item.kind == .episode ? item.seasonNumber : nil,
                  episode: item.kind == .episode ? item.episodeNumber : nil,
                  language: language)
    }
}

/// The search itself, shared by every platform's finder.
struct SubtitleFinderContent: View {
    let model: SubtitleFinderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Find Subtitles").font(.title2.bold())
            Text(model.queryLine).foregroundStyle(.secondary).lineLimit(1)
            if model.needsKey {
                SubtitleKeySetup { Task { await model.runSearch() } }
            } else {
                HStack {
                    Button("Language: \(model.languageName)") { Task { await model.cycleLanguage() } }
                    Button("Search Again") { Task { await model.runSearch() } }
                }
                if let working = model.working { Label(working, systemImage: "arrow.down.circle") }
                if let message = model.message { Text(message).foregroundStyle(.orange) }
                if model.searching {
                    ProgressView()
                } else if model.results.isEmpty, model.message == nil {
                    Text("Nothing found. Try another language.").foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.results) { result in
                            Button { Task { await model.pick(result) } } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(result.release).lineLimit(2)
                                    Text(Self.detail(of: result)).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            if let note = model.noteText { Text(note).font(.caption).foregroundStyle(.secondary) }
            Button("Close") { model.dismiss() }
        }
        .task { await model.runSearch() }
    }

    private static func detail(of result: OnlineSubtitleResult) -> String {
        var parts = [result.language.uppercased()]
        if result.hearingImpaired { parts.append("SDH") }
        if let score = result.matchScore { parts.append("\(Int((score * 100).rounded()))% match") }
        if result.isFullSeason { parts.append("Season pack") }
        if let author = result.author, !author.isEmpty { parts.append(author) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// What to do without a key: sign up, copy the key, paste it here.
struct SubtitleKeySetup: View {
    /// Called once a key is saved, to search with it.
    let saved: @MainActor () -> Void
    @State private var key = ""

    private static let signUp = URL(string: "https://subdl.com")

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Searching needs a free SubDL key").font(.headline)
            Text("1. Sign up at subdl.com. It's free: 2,000 searches and 50 downloads a day.")
            Text("2. Copy the API key from your account.")
            Text("3. Paste it below. It's kept in this device's Keychain.")
            #if os(tvOS)
            Text("subdl.com").font(.callout.monospaced()).foregroundStyle(.secondary)
            #else
            if let signUp = Self.signUp { Link("Sign up at subdl.com", destination: signUp) }
            #endif
            HStack {
                TextField("SubDL API key", text: $key)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(save)
                Button("Save and Search", action: save)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func save() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = KeychainStore.set(trimmed, for: .subdlAPIKey)
        key = ""
        saved()
    }
}

#if !os(tvOS)
/// The finder as a sheet from a player's Subtitles menu.
struct SubtitleFinderSheet: View {
    let model: SubtitleFinderModel

    var body: some View {
        SubtitleFinderContent(model: model)
            .padding(32)
            .frame(minWidth: 520, idealWidth: 560, minHeight: 460)
    }
}
#endif
