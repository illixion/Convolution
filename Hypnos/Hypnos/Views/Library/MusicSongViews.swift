/*
 Hypnos - Music section: song rows and the menu every song, album, artist and playlist shares.
 */

import SwiftUI

/// What the playlist screen hands a row while the listener is arranging it.
struct MusicPlaylistEditing {
    var remove: () -> Void
    var moveUp: (() -> Void)?
    var moveDown: (() -> Void)?
}

struct MusicSongRow: View {
    let song: JellyfinMusicItem
    /// Where the song sits in `list`; a song can be in a playlist twice.
    let position: Int
    let list: [JellyfinMusicItem]
    /// Show the track number where the artwork would be (inside an album).
    var showsTrackNumber = false
    /// Lay the row out as a table row: artist, album, plays and time each in a column under `MusicSongColumnHeader`.
    var columns = false
    var editing: MusicPlaylistEditing?
    @Environment(\.musicActions) private var actions
    private let music = JellyfinMusicSession.shared
    private let userState = MusicUserState.shared

    var body: some View {
        let isCurrent = music.current?.id == song.id
        HStack(spacing: 12) {
            if let editing {
                Button(role: .destructive, action: editing.remove) { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                    .buttonStyle(.plain).accessibilityLabel("Remove from Playlist")
            }
            HStack(spacing: 14) {
                leading(isCurrent: isCurrent)
                if columns {
                    HStack(spacing: 8) {
                        Text(song.Name).foregroundStyle(isCurrent ? Color.accentColor : .primary).lineLimit(1)
                        qualityBadge
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    MusicArtistLine(item: song).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    MusicAlbumLink(item: song).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Text(song.UserData?.PlayCount.flatMap { $0 > 0 ? String($0) : nil } ?? "")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: MusicColumns.plays, alignment: .trailing)
                    Text(song.RunTimeTicks != nil ? JellyfinMusicItem.clock(song.seconds) : "")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: MusicColumns.time, alignment: .trailing)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.Name).foregroundStyle(isCurrent ? Color.accentColor : .primary).lineLimit(1)
                        MusicSongSubtitle(song: song, showsAlbum: !showsTrackNumber)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
            }
            // The row plays; the names inside it are links of their own, which a Button around the row would swallow.
            .musicRowGaze()
            .onTapGesture { music.play(song, from: list, at: position) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(song.Name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Play") { music.play(song, from: list, at: position) }
            if !columns { qualityBadge }
            if userState.isFavorite(song) {
                Image(systemName: "heart.fill").font(.caption).foregroundStyle(.pink).accessibilityLabel(String(localized: "music.song.isFavorite", defaultValue: "Favorite", comment: "Accessibility label of the heart shown next to a song that is a favorite (a state, not an action)"))
                    .frame(width: columns ? MusicColumns.heart : nil)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            } else if columns {
                Color.clear.frame(width: MusicColumns.heart, height: 1)
            }
            if !columns, song.RunTimeTicks != nil {
                Text(JellyfinMusicItem.clock(song.seconds)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let editing {
                VStack(spacing: 0) {
                    Button { editing.moveUp?() } label: { Image(systemName: "chevron.up") }
                        .disabled(editing.moveUp == nil).accessibilityLabel("Move Up")
                    Button { editing.moveDown?() } label: { Image(systemName: "chevron.down") }
                        .disabled(editing.moveDown == nil).accessibilityLabel("Move Down")
                }
                .buttonStyle(.plain).font(.caption)
            } else {
                #if !os(tvOS)
                Menu { MusicItemMenu(item: song) } label: { Image(systemName: "ellipsis").frame(width: MusicColumns.menu, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("More for \(song.Name)")
                #endif
            }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
        .contextMenu { MusicItemMenu(item: song) }
        // A heart, the playing marker and Edit's buttons settle in rather than appear.
        .animation(.smooth(duration: 0.22), value: userState.isFavorite(song))
        .animation(.smooth(duration: 0.22), value: isCurrent)
        .animation(.smooth(duration: 0.22), value: music.isPlaying)
        .animation(.smooth(duration: 0.22), value: editing == nil)
    }

    @ViewBuilder
    private var qualityBadge: some View {
        if song.quality?.isLossless == true {
            Text(song.quality?.isHiRes == true ? "Hi-Res" : "Lossless", comment: "Audio quality badge")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .overlay(Capsule().stroke(.secondary.opacity(0.5)))
                .accessibilityLabel(song.quality?.isHiRes == true ? "Hi-Res Lossless" : "Lossless")
        }
    }

    @ViewBuilder
    private func leading(isCurrent: Bool) -> some View {
        if showsTrackNumber {
            ZStack {
                if isCurrent {
                    Image(systemName: music.isPlaying ? "waveform" : "pause.fill").foregroundStyle(Color.accentColor)
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.opacity)
                } else {
                    Text(song.IndexNumber.map(String.init) ?? "–").foregroundStyle(.secondary).monospacedDigit()
                        .transition(.opacity)
                }
            }
            .frame(width: 30)
        } else {
            MusicArtwork(item: song, music: music)
                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if isCurrent {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35))
                            Image(systemName: music.isPlaying ? "waveform" : "pause.fill").foregroundStyle(.white)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .transition(.opacity)
                    }
                }
        }
    }
}

extension View {
    /// Makes the whole of a song row (cover, title and the empty space to its right) one gaze target. A row's
    /// tap is a gesture, not a Button, so visionOS has nothing to highlight, and the artist and album links inside
    /// it (which do have a highlight) took every look. With this the row lights up wherever the eyes land on it
    /// and a link still takes over when they land on the link's own text. Two points high so the highlight clears
    /// the text; no sideways padding, which would knock the songs table's columns out of line with its header.
    @ViewBuilder
    func musicRowGaze() -> some View {
        #if os(visionOS) || os(iOS)
        padding(.vertical, 4)
            .contentShape(.interaction, Rectangle())
            .contentShape(.hoverEffect, .rect(cornerRadius: 10))
            .hoverEffect(.highlight)
        #else
        padding(.vertical, 4).contentShape(Rectangle())
        #endif
    }
}

/// Widths the songs table keeps in step between its header and its rows.
enum MusicColumns {
    static let artwork: CGFloat = 44
    static let plays: CGFloat = 56
    static let time: CGFloat = 56
    static let heart: CGFloat = 20
    static let menu: CGFloat = 28
}

/// The header of the songs table. A column that can sort shows the direction when it is the one in force.
struct MusicSongColumnHeader: View {
    let sort: MusicSort?
    let descending: Bool
    let onSort: ((MusicSort) -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 14) {
                Color.clear.frame(width: MusicColumns.artwork, height: 1)
                column(LocalizedStringResource("Name", comment: "Song list column"), .title).frame(maxWidth: .infinity, alignment: .leading)
                column("Artist", .artist).frame(maxWidth: .infinity, alignment: .leading)
                column("Album", .album).frame(maxWidth: .infinity, alignment: .leading)
                column(LocalizedStringResource("Plays", comment: "Song list column: play count"), .plays).frame(width: MusicColumns.plays, alignment: .trailing)
                column(LocalizedStringResource("Time", comment: "Song list column: song length"), .time).frame(width: MusicColumns.time, alignment: .trailing)
            }
            Color.clear.frame(width: MusicColumns.heart, height: 1)
            Color.clear.frame(width: MusicColumns.menu, height: 1)
        }
        .font(.caption.weight(.semibold))
        .padding(.vertical, 8)
        .background(.thinMaterial)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func column(_ title: LocalizedStringResource, _ key: MusicSort) -> some View {
        let active = sort == key
        let label = HStack(spacing: 3) {
            Text(title)
            if active { Image(systemName: descending ? "chevron.down" : "chevron.up").font(.caption2) }
        }
        .foregroundStyle(active ? Color.primary : .secondary)
        if let onSort {
            Button { onSort(key) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Sort by \(String(localized: title))", comment: "Accessibility; the argument is a column such as Artist"))
                .accessibilityValue(active ? (descending ? String(localized: "Descending") : String(localized: "Ascending")) : "")
        } else {
            label
        }
    }
}

/// The actions of one song, album, artist, playlist or genre. Rows, tiles, headers and Now Playing all show it.
struct MusicItemMenu: View {
    let item: JellyfinMusicItem
    @Environment(\.musicActions) private var actions
    @Environment(\.musicOpen) private var open
    private let userState = MusicUserState.shared

    var body: some View {
        // A genre is a whole slice of the library; adding or favoriting it is never what a tap means.
        if item.Type == "MusicGenre" { EmptyView() } else { menu }
    }

    @ViewBuilder
    private var menu: some View {
        if let actions {
            Section {
                Button("Play Next", systemImage: "text.insert") { Task { await actions.playNext(item) } }
                Button("Add to Up Next", systemImage: "text.append") { Task { await actions.addToQueue(item) } }
                if item.Type != "Playlist" {
                    Button("Add to Playlist…", systemImage: "text.badge.plus") { Task { await actions.addToPlaylist(item) } }
                }
                Button("Start Station", systemImage: "dot.radiowaves.left.and.right") { Task { await actions.startStation(item) } }
            }
        }
        Section {
            let favorite = userState.isFavorite(item)
            Button(favorite ? "Remove from Favorites" : "Favorite", systemImage: favorite ? "heart.slash" : "heart") {
                Task { await userState.toggleFavorite(item, actions: actions) }
            }
            if item.isSong {
                MusicStarsMenu(item: item)
            }
        }
        MusicGoToItems(item: item)
        if let actions, actions.isAdministrator, item.Type != "Playlist" {
            Section { Button("Get Info…", systemImage: "info.circle") { actions.showInfo(item) } }
        }
    }
}

/// "Go to Album" and "Go to Artist" for a song, or "Go to Artist" for an album: the menu spelling of the name links.
struct MusicGoToItems: View {
    let item: JellyfinMusicItem
    @Environment(\.musicOpen) private var open

    var body: some View {
        if let open, item.isSong || item.Type == "MusicAlbum" {
            Section {
                if item.isSong, let album = item.albumReference() {
                    Button("Go to Album", systemImage: "square.stack") { open(album) }
                }
                let artists = item.artistRefs.compactMap { ref in JellyfinMusicItem.artistReference(ref).map { (ref, $0) } }
                ForEach(Array(artists.enumerated()), id: \.offset) { _, pair in
                    Button(artists.count > 1 ? "Go to \(pair.0.name)" : "Go to Artist", systemImage: "music.mic") { open(pair.1) }
                }
            }
        }
    }
}

struct MusicStarsMenu: View {
    let item: JellyfinMusicItem
    @Environment(\.musicActions) private var actions
    private let userState = MusicUserState.shared

    var body: some View {
        let current = userState.stars(item)
        Menu("Rating", systemImage: current > 0 ? "star.fill" : "star") {
            ForEach((1...5).reversed(), id: \.self) { stars in
                Button {
                    Task { await userState.setStars(item, stars: current == stars ? 0 : stars, actions: actions) }
                } label: {
                    let text = String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars)
                    if current == stars { Label(text, systemImage: "checkmark") } else { Text(text) }
                }
            }
            if current > 0 {
                Button("Clear Rating", systemImage: "xmark") { Task { await userState.setStars(item, stars: 0, actions: actions) } }
            }
        }
    }
}
