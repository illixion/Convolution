/*
 Hypnos - Library browse & search (visionOS, iOS, macOS)

 The library-wide counterpart to the home screen's shelves: a grid of
 every movie/show, filterable by kind and genre, sortable, with an A-Z jump
 index (leading "The"/"A"/"An" ignored, see `LibraryTitleIndex`) and searchable, for when what's wanted
 isn't already on Continue Watching / Next Up / Recently Added. Reuses the
 same `LibraryPosterLockup` cell the shelves use and lands on the same
 `LibraryDetailView` destination — this view adds no new navigation target,
 just a second way to get an item onto the existing `NavigationPath`.
 */

import SwiftUI

/// Pushed onto `LibraryTabRootView`'s `NavigationPath` to open the browse
/// grid, optionally pre-filtered to one kind.
struct LibraryBrowseRequest: Hashable {
    var kind: LibraryItemKind?
    var genre: String?
}

@MainActor
@Observable
final class LibraryBrowseViewModel {
    private(set) var items: [LibraryItem] = []
    private(set) var isLoading = false
    private(set) var hasMore = true
    private(set) var error: String?
    private(set) var genres: [String] = []
    private(set) var letterIndex: LibraryLetterIndex?
    /// Position in the whole listing of `items[0]`; above zero after a letter jump.
    private(set) var windowStart = 0
    /// Bumped whenever the grid should scroll back to its top.
    private(set) var scrollToTopToken = 0
    private(set) var currentLetter: String?

    var kind: LibraryItemKind?
    var genre: String?
    var sort: LibraryBrowseSort = .title
    var searchText = ""

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }
    var offersLetterJump: Bool { sort.supportsLetterJump && !isSearching && letterIndex != nil }
    var canLoadEarlier: Bool { windowStart > 0 && !isSearching }

    private let pageSize = 50
    private var library: JellyfinLibrary?
    /// Guards against a slow page landing after the filter changed and a
    /// newer load already started.
    private var loadToken = UUID()

    func start(kind: LibraryItemKind?, genre: String?) async {
        self.kind = kind
        self.genre = genre
        library = LibraryService.current()
        await refreshGenres()
        await reload()
    }

    /// Called when the kind changes: the genres on offer change with it.
    func kindChanged() async {
        await refreshGenres()
        await reload()
    }

    private func refreshGenres() async {
        guard let library else { return }
        genres = (try? await library.browseGenres(kind: kind)) ?? []
        if let genre, !genres.contains(genre) { self.genre = nil }
    }

    /// Restarts from `offset` (the top by default); call when the kind,
    /// genre, sort or search text changes.
    func reload(from offset: Int = 0) async {
        let token = UUID()
        loadToken = token
        items = []
        windowStart = isSearching ? 0 : offset
        hasMore = true
        error = nil
        if offset == 0 { scrollToTopToken += 1 }
        async let index: Void = refreshLetterIndex(token: token)
        await loadNextPage(token: token)
        await index
    }

    private func refreshLetterIndex(token: UUID) async {
        guard let library, sort.supportsLetterJump, !isSearching else {
            letterIndex = nil
            return
        }
        // A jump reloads the grid but not the index: the filter hasn't changed.
        if letterIndex != nil, letterIndexKey == indexKey { return }
        let index = try? await library.browseLetterIndex(kind: kind, genre: genre)
        guard token == loadToken else { return }
        letterIndex = index
        letterIndexKey = indexKey
    }

    private var letterIndexKey: String?
    private var indexKey: String { "\(kind?.rawValue ?? "all")|\(genre ?? "")" }

    /// Jumps the grid to the first title under `letter` (the next letter
    /// that has titles when it has none).
    func jump(to letter: String) async {
        guard let offset = letterIndex?.offset(for: letter) else { return }
        currentLetter = letter
        // Start on a page boundary's worth of context: exactly at the title.
        await reload(from: offset)
        scrollToTopToken += 1
    }

    func loadNextPage() async {
        await loadNextPage(token: loadToken)
    }

    /// Adds the page of titles above the window; returns the id of the item
    /// that was first so the view can keep it in place.
    func loadEarlier() async -> String? {
        guard let library, canLoadEarlier, !isLoading, let anchor = items.first?.id else { return nil }
        let token = loadToken
        isLoading = true
        defer { isLoading = false }
        let start = max(0, windowStart - pageSize)
        do {
            let page = try await library.browse(kind: kind, genre: genre, sort: sort,
                                                startIndex: start, limit: windowStart - start)
            guard token == loadToken else { return nil }
            items.insert(contentsOf: page, at: 0)
            windowStart = start
            return anchor
        } catch {
            return nil
        }
    }

    /// Swaps in the server's copy of one item after a watched/favorite change.
    func replace(_ item: LibraryItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }

    private func loadNextPage(token: UUID) async {
        guard let library, hasMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        do {
            let page: [LibraryItem]
            if query.isEmpty {
                page = try await library.browse(kind: kind, genre: genre, sort: sort,
                                                startIndex: windowStart + items.count, limit: pageSize)
            } else {
                // The server-side search endpoint isn't paginated; one call
                // replaces the whole result set rather than appending pages.
                page = try await library.search(query, kind: kind, genre: genre)
            }
            guard token == loadToken else { return }
            if query.isEmpty {
                items.append(contentsOf: page)
                hasMore = page.count == pageSize
            } else {
                items = page
                hasMore = false
            }
        } catch is CancellationError {
        } catch let urlError as URLError where urlError.code == .cancelled {
        } catch {
            guard token == loadToken else { return }
            self.error = error.localizedDescription
        }
    }
}

struct LibraryBrowseView: View {
    let request: LibraryBrowseRequest
    let playback: LibraryPlayback

    @State private var model = LibraryBrowseViewModel()
    /// Cancelled and replaced on every keystroke so only the last one, after
    /// a pause, actually reloads.
    @State private var searchDebounce: Task<Void, Never>?
    @State private var jumpTask: Task<Void, Never>?
    @Environment(\.libraryMetrics) private var metrics

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: metrics.poster.width), spacing: metrics.lockupSpacing)]
    }

    var body: some View {
        VStack(spacing: 0) {
            if !model.genres.isEmpty {
                LibraryGenreChips(genres: model.genres, selection: $model.genre)
            }
            content
        }
        .measuresLibraryMetrics()
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Kind", selection: $model.kind) {
                    Text("All").tag(LibraryItemKind?.none)
                    Text("Movies").tag(LibraryItemKind?.some(.movie))
                    Text("Shows").tag(LibraryItemKind?.some(.series))
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort By", selection: $model.sort) {
                        ForEach(LibraryBrowseSort.allCases) { sort in
                            Label(sort.label, systemImage: sort.systemImage).tag(sort)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .disabled(model.isSearching)
            }
        }
        .searchable(text: $model.searchText, prompt: "Search movies and shows")
        .task { await model.start(kind: request.kind, genre: request.genre) }
        .onChange(of: model.kind) { _, _ in Task { await model.kindChanged() } }
        .onChange(of: model.genre) { _, _ in Task { await model.reload() } }
        .onChange(of: model.sort) { _, _ in Task { await model.reload() } }
        .onChange(of: model.searchText) { _, _ in
            searchDebounce?.cancel()
            searchDebounce = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await model.reload()
            }
        }
    }

    private var title: String {
        if let genre = model.genre { return genre }
        return switch request.kind {
        case .movie: "Movies"
        case .series: "Shows"
        default: "Browse"
        }
    }

    @ViewBuilder private var content: some View {
        if model.items.isEmpty, model.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.items.isEmpty, let error = model.error {
            ContentUnavailableView {
                Label("Can't Load Library", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await model.reload() } }
            }
        } else if model.items.isEmpty, model.isSearching {
            ContentUnavailableView.search(text: model.searchText)
        } else if model.items.isEmpty {
            ContentUnavailableView("Nothing Here Yet", systemImage: "film.stack",
                                   description: Text(model.genre == nil
                                       ? "Movies and shows added to your Jellyfin server appear here."
                                       : "No titles under this genre."))
        } else {
            grid
        }
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Color.clear.frame(height: 0).id(LibraryBrowseAnchor.top)
                if model.canLoadEarlier {
                    Button {
                        Task {
                            if let anchor = await model.loadEarlier() {
                                proxy.scrollTo(anchor, anchor: .top)
                            }
                        }
                    } label: {
                        Label("Earlier Titles", systemImage: "chevron.up")
                    }
                    .padding(.top, metrics.gutter / 2)
                }
                LazyVGrid(columns: columns, spacing: metrics.lockupSpacing) {
                    ForEach(model.items) { item in
                        NavigationLink(value: item) {
                            LibraryPosterLockup(item: item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            LibraryItemContextMenu(item: item, playback: playback, showsDetails: false,
                                                   onUpdated: { model.replace($0) })
                        }
                        .id(item.id)
                        .onAppear {
                            guard item == model.items.last else { return }
                            Task { await model.loadNextPage() }
                        }
                    }
                }
                .padding(metrics.gutter)
                .padding(.trailing, model.offersLetterJump ? 28 : 0)
            }
            .onChange(of: model.scrollToTopToken) { _, _ in
                proxy.scrollTo(LibraryBrowseAnchor.top, anchor: .top)
            }
            .overlay(alignment: .trailing) {
                if model.offersLetterJump, let index = model.letterIndex {
                    LibraryLetterRail(index: index, current: model.currentLetter) { letter in
                        jumpTask?.cancel()
                        jumpTask = Task { await model.jump(to: letter) }
                    }
                    .padding(.trailing, 6)
                }
            }
        }
    }
}

private enum LibraryBrowseAnchor { case top }

/// A horizontal row of genre chips: All, then each genre the library has.
private struct LibraryGenreChips: View {
    let genres: [String]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", isSelected: selection == nil) { selection = nil }
                ForEach(genres, id: \.self) { genre in
                    chip(genre, isSelected: selection == genre) { selection = genre }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
    }

    private func chip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.thinMaterial), in: Capsule())
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The A-Z strip down the grid's edge: tap or slide a finger along it to jump.
/// Letters with no titles are dimmed and land on the next one that has some.
private struct LibraryLetterRail: View {
    let index: LibraryLetterIndex
    let current: String?
    let onSelect: (String) -> Void

    @State private var dragged: String?
    private let rowHeight: CGFloat = 16
    private let spacing: CGFloat = 2
    private let inset: CGFloat = 6

    var body: some View {
        VStack(spacing: spacing) {
            ForEach(LibraryTitleIndex.letters, id: \.self) { letter in
                Text(letter)
                    .font(.caption2.weight(letter == (dragged ?? current) ? .bold : .medium))
                    .foregroundStyle(letter == (dragged ?? current) ? AnyShapeStyle(.tint)
                                     : index.hasTitles(under: letter) ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .frame(width: 22, height: rowHeight)
                    .accessibilityLabel(letter == "#" ? "Numbers and symbols" : letter)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onSelect(letter) }
            }
        }
        .padding(.vertical, inset)
        .background(.thinMaterial, in: Capsule())
        .contentShape(Rectangle())
        #if !os(tvOS)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let row = Int((value.location.y - inset) / (rowHeight + spacing))
                let letters = LibraryTitleIndex.letters
                let letter = letters[min(max(row, 0), letters.count - 1)]
                guard letter != dragged else { return }
                dragged = letter
                onSelect(letter)
            }
            .onEnded { _ in dragged = nil })
        #endif
    }
}
