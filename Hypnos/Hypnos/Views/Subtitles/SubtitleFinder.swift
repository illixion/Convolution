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

    /// The result id of the stored subtitle showing now, for the row's checkmark.
    private let activeID: @MainActor () -> String?

    typealias Search = @MainActor (OnlineSubtitleQuery) async throws -> [OnlineSubtitleResult]
    typealias Add = @MainActor (OnlineSubtitleResult, OnlineSubtitleQuery) async -> String?

    private let search: Search
    /// What is stored for the video (see `OnlineSubtitleStore`).
    private let saved: @MainActor (OnlineSubtitleQuery) async -> [SavedSubtitle]
    private let add: Add
    private let close: @MainActor () -> Void

    static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"),
        ("pt", "Portuguese"), ("nl", "Dutch"), ("sv", "Swedish"), ("pl", "Polish"), ("ru", "Russian"),
        ("tr", "Turkish"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"),
    ]

    init(query: OnlineSubtitleQuery,
         search: @escaping Search,
         saved: @escaping @MainActor (OnlineSubtitleQuery) async -> [SavedSubtitle] = { _ in [] },
         add: @escaping Add,
         note: @escaping @MainActor () -> String? = { nil },
         activeID: @escaping @MainActor () -> String? = { nil },
         close: @escaping @MainActor () -> Void) {
        self.query = query
        self.search = search
        self.saved = saved
        self.add = add
        self.note = note
        self.activeID = activeID
        self.close = close
    }

    var languageName: String {
        Self.languages.first { $0.code == query.language }?.name ?? query.language.uppercased()
    }

    var noteText: String? { note() }

    /// Whether this result is the stored subtitle showing now.
    func isShowing(_ result: OnlineSubtitleResult) -> Bool { activeID() == result.nID }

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
        let stored = await savedResults(query)
        // A key another device gave the server, or this one's for the server.
        await SubdlKeySync.refresh()
        do {
            results = Self.merging(try await search(query), stored: stored)
        } catch let error as OnlineSubtitleError {
            // Stored subtitles need no key or network: show them, and the way to a key beside them.
            results = Self.merging([], stored: stored)
            if case .noKey = error { needsKey = stored.isEmpty } else { message = error.localizedDescription }
        } catch {
            results = Self.merging([], stored: stored)
            message = error.localizedDescription
        }
    }

    /// Stored subtitles in the search's language, as results.
    private func savedResults(_ query: OnlineSubtitleQuery) async -> [SavedSubtitle] {
        let language = OnlineSubtitleStores.twoLetter(query.language)
        return await saved(query).filter { $0.language == language }
    }

    /// Stored ones first (marked), then the search's, each stored subtitle once even when the search missed it.
    static func merging(_ found: [OnlineSubtitleResult], stored: [SavedSubtitle]) -> [OnlineSubtitleResult] {
        var byID = Dictionary(found.map { ($0.nID, $0) }, uniquingKeysWith: { first, _ in first })
        var head: [OnlineSubtitleResult] = []
        for saved in stored {
            var result = byID.removeValue(forKey: saved.id)
                ?? OnlineSubtitleResult(release: saved.release, language: saved.language, author: nil, hearingImpaired: false,
                                        isFullSeason: false, nID: saved.id, matchScore: nil)
            result.isSaved = true
            result.savedDelay = saved.delay
            head.append(result)
        }
        return head + found.filter { byID[$0.nID] != nil }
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
    /// The finder for this video, the same on every platform: a stored subtitle is marked and shown at once;
    /// a new one is downloaded into the video's store (the Jellyfin server's when the title is a Library
    /// title and the server has a SubDL key, else this device's) and shown with its timing.
    @MainActor
    func onlineFinder(close: @escaping @MainActor () -> Void) -> SubtitleFinderModel {
        let language = SubtitlePreference.languageCode ?? Locale.current.language.languageCode?.identifier ?? "en"
        var query = onlineQuery ?? OnlineSubtitleQuery(title: "", language: language)
        query.language = language
        // Chosen at the first search; both the search and the pick use the same store.
        final class Route { var store: (any OnlineSubtitleStore)? }
        let route = Route()
        func store(_ query: OnlineSubtitleQuery) async -> any OnlineSubtitleStore {
            if let kept = route.store { return kept }
            let made = await OnlineSubtitleStores.store(for: query)
            route.store = made
            return made
        }
        return SubtitleFinderModel(query: query,
                                   search: { try await store($0).search($0) },
                                   saved: { await store($0).saved(for: $0) },
                                   add: { [weak self] result, query in
                                       guard let self else { return nil }
                                       do {
                                           let store = await store(query)
                                           let url = try await store.file(for: result, query: query)
                                           var delay = result.savedDelay
                                           if !result.isSaved { delay = 0 }
                                           await self.loadFile(at: url, saved: ActiveSavedSubtitle(store: store, id: result.nID, query: query, delay: delay))
                                           if !result.isSaved { _ = await self.refreshTracks() }
                                           return self.fileError
                                       } catch {
                                           return error.localizedDescription
                                       }
                                   },
                                   note: { route.store?.keptNote },
                                   activeID: { [weak self] in self?.activeSaved?.id },
                                   close: close)
    }
}

extension OnlineSubtitleQuery {
    /// From a video the player plays: its title and, when it has one, its file name (the best match).
    @MainActor
    init(video: GalleryVideo) {
        self.init(title: video.title ?? video.fileName ?? "", language: "en")
        fileName = video.fileName
        jellyfinItemId = LibraryPlaybackCoordinator.jellyfinItemId(fromVideoIdentity: video.identity)
    }

    /// From a Library item: an episode searches as "Series S02E20" (its own title is the episode's name,
    /// which SubDL can't place), a film as "Title Year".
    init(item: LibraryItem, language: String = "en") {
        self.init(title: item.kind == .episode ? item.seriesName ?? item.title : item.title,
                  year: item.kind == .movie ? item.year : nil,
                  season: item.kind == .episode ? item.seasonNumber : nil,
                  episode: item.kind == .episode ? item.episodeNumber : nil,
                  language: language)
        jellyfinItemId = item.id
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
                                HStack(alignment: .top, spacing: 12) {
                                    if result.isSaved {
                                        Image(systemName: model.isShowing(result) ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                                            .foregroundStyle(model.isShowing(result) ? Color.accentColor : Color.green)
                                            .accessibilityLabel(model.isShowing(result) ? "Showing" : "Downloaded")
                                    }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(result.release).lineLimit(2)
                                        Text(Self.detail(of: result)).font(.caption).foregroundStyle(.secondary)
                                    }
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
        if result.isSaved { parts.append(String(localized: "Downloaded")) }
        if result.isSaved, result.savedDelay != 0 { parts.append(String(format: "%+.1f s", result.savedDelay)) }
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
            Text("3. Paste it below. It's kept in this device's Keychain, and on your Jellyfin server when it has the plugin, so your other devices need no setup.")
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
        key = ""
        Task {
            await SubdlKeySync.save(trimmed)
            saved()
        }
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
