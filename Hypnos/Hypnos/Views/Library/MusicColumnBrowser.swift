/*
 Hypnos - Music section: the Column Browser.

 iTunes's Genre / Artist / Album panes above the song list (View > Column Browser). Picking a genre narrows the
 artists, picking an artist narrows the albums, and the songs below show the most specific pick: an album's songs,
 else the artist's, else the genre's, else every song. Each pane is an ordinary cached `MusicListing`, so it pages
 like the grids do and a pick that was seen before is there at once. "All" clears a pane and the ones after it.
 */

import SwiftUI

enum MusicColumnPreference {
    static let key = "jellyfinMusic.columns"
}

/// What is picked in the three panes.
struct MusicColumnSelection: Equatable {
    var genre: JellyfinMusicItem?
    var artist: JellyfinMusicItem?
    var album: JellyfinMusicItem?

    /// The songs list for this pick: the most specific one, laid over `base` (its section, order and search).
    func songsRequest(from base: MusicRequest) -> MusicRequest {
        var request = base
        if let album { request.albumID = album.id }
        else if let artist { request.artistID = artist.id }
        else if let genre { request.genreID = genre.id }
        return request
    }
}

struct MusicColumnBrowser: View {
    @Binding var selection: MusicColumnSelection

    var body: some View {
        HStack(spacing: 0) {
            MusicColumnPane(title: "Genres", all: "All Genres",
                            request: MusicRequest(section: .genres),
                            selected: Binding(get: { selection.genre },
                                              set: { selection = MusicColumnSelection(genre: $0) }))
            Divider()
            MusicColumnPane(title: "Artists", all: "All Artists",
                            request: MusicRequest(section: .artists, genreID: selection.genre?.id),
                            selected: Binding(get: { selection.artist },
                                              set: { selection = MusicColumnSelection(genre: selection.genre, artist: $0) }))
            Divider()
            MusicColumnPane(title: "Albums", all: "All Albums",
                            request: albumsRequest,
                            selected: Binding(get: { selection.album },
                                              set: { selection.album = $0 }))
        }
        #if DEBUG
        .task {
            guard let name = MusicDebugLaunch.columnGenre, selection.genre == nil else { return }
            let genres = MusicCatalog.shared.listing(for: MusicRequest(section: .genres))
            try? await Task.sleep(for: .seconds(5))
            await genres.loadIfNeeded()
            selection = MusicColumnSelection(genre: genres.items.first { $0.Name.localizedCaseInsensitiveContains(name) })
        }
        #endif
        .frame(height: 190)
        .background(.thinMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var albumsRequest: MusicRequest {
        if let artist = selection.artist { return MusicRequest(section: .albums, artistID: artist.id) }
        if let genre = selection.genre { return MusicRequest(section: .albums, genreID: genre.id) }
        return MusicRequest(section: .albums)
    }
}

private struct MusicColumnPane: View {
    let title: LocalizedStringKey
    let all: LocalizedStringKey
    let request: MusicRequest
    @Binding var selected: JellyfinMusicItem?
    @State private var listing: MusicListing

    init(title: LocalizedStringKey, all: LocalizedStringKey, request: MusicRequest, selected: Binding<JellyfinMusicItem?>) {
        self.title = title
        self.all = all
        self.request = request
        _selected = selected
        _listing = State(initialValue: MusicCatalog.shared.listing(for: request))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    row(Text(all).fontWeight(.medium), isSelected: selected == nil) { selected = nil }
                    ForEach(listing.items) { item in
                        row(Text(item.Name), isSelected: selected?.id == item.id) { selected = item }
                            .onAppear { if item.id == listing.items.last?.id, listing.hasMore { Task { await listing.loadMore() } } }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity)
        // Reloads when the request changes and when the library behind it does (an account, a server), as the
        // section's own lists do: a pane that loaded before the sign-in settled would otherwise stay empty.
        .task(id: LoadKey(request: request, configuration: MusicService.shared.configurationKey)) {
            listing = MusicCatalog.shared.listing(for: request)
            await listing.loadIfNeeded()
        }
    }

    private struct LoadKey: Hashable {
        let request: MusicRequest
        let configuration: String
    }

    private func row(_ label: some View, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isSelected ? Color.accentColor.opacity(0.28) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
