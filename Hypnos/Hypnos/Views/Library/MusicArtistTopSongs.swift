/*
 Hypnos - Music section: an artist's Top Songs.

 iTunes put an artist's most played songs above their albums; this is the same shelf, five songs by play count
 under the artist's header. It reads the artist's songs ordered by plays (`MusicRequest.sorts` offers `.plays` for
 them) and shows only songs that have been played, so a library nobody has listened to yet has no shelf rather than
 an arbitrary five. Tapping a row plays the shelf from there, like any song list.
 */

import SwiftUI

struct MusicArtistTopSongs: View {
    let artist: JellyfinMusicItem
    @State private var songs: [JellyfinMusicItem] = []
    @Environment(\.musicActions) private var actions

    private static let count = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !songs.isEmpty {
                Text("Top Songs").font(.title3.bold())
                VStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                        MusicSongRow(song: song, position: index, list: songs)
                        if index < songs.count - 1 { Divider() }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.3), value: songs.map(\.id))
        .task(id: artist.id) { await load() }
        .onChange(of: actions?.revision) { Task { await load() } }
    }

    private func load() async {
        guard let backend = MusicService.shared.current else { return }
        var request = MusicRequest(section: .songs, artistID: artist.id)
        request.sort = .plays
        request.descending = true
        guard let page = try? await backend.musicPage(request, start: 0, limit: Self.count * 3) else { return }
        // Only what has been listened to; a song is in the shelf once, whichever album holds it.
        var seen = Set<String>()
        songs = page.Items
            .filter { ($0.UserData?.PlayCount ?? 0) > 0 && seen.insert($0.id).inserted }
            .prefix(Self.count)
            .map { $0 }
    }
}
