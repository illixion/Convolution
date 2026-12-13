/*
 Hypnos - Music section: every song by an artist, under their albums.

 An artist's page is its albums (and Top Songs above them). This is the rest: the artist's whole song list as a
 collapsed section, so a song can be found and played without knowing which album holds it. It loads when it is
 first opened, a page at a time like any song list, and plays from the tapped row like one too.
 */

import SwiftUI

struct MusicArtistAllSongs: View {
    let artist: JellyfinMusicItem
    @State private var expanded = false
    @State private var listing: MusicListing
    @Environment(\.musicActions) private var actions

    init(artist: JellyfinMusicItem) {
        self.artist = artist
        _listing = State(initialValue: MusicCatalog.shared.listing(for: Self.request(for: artist)))
    }

    private static func request(for artist: JellyfinMusicItem) -> MusicRequest {
        MusicRequest(section: .songs, artistID: artist.id)
    }

    private var loadKey: String { "\(MusicService.shared.configurationKey)|\(artist.id)|\(expanded)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.smooth(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Text("All Songs").font(.title2.bold())
                    if expanded, !listing.songs.isEmpty {
                        Text(verbatim: "\(listing.songs.count)\(listing.hasMore ? "+" : "")")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .musicRowGaze()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("All Songs")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityHint(expanded ? "Hides the artist's songs" : "Shows every song by this artist")

            if expanded {
                LazyVStack(spacing: 0) {
                    ForEach(Array(listing.songs.enumerated()), id: \.offset) { index, song in
                        MusicSongRow(song: song, position: index, list: listing.songs)
                    }
                }
                .padding(.top, 8)
                .transition(.opacity)
                if let error = listing.error {
                    VStack(spacing: 12) {
                        Text(error).foregroundStyle(.secondary)
                        Button("Try Again") { Task { await listing.loadMore() } }
                    }
                    .frame(maxWidth: .infinity).padding(.top, 12)
                } else if listing.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 12)
                } else if listing.hasMore {
                    Button("Load More") { Task { await listing.loadMore() } }
                        .frame(maxWidth: .infinity).padding(.top, 12)
                }
            }
        }
        .task(id: loadKey) { if expanded { await listing.loadIfNeeded() } }
        .onChange(of: actions?.revision) { if expanded { Task { await listing.refresh() } } }
    }
}
