/*
 Hypnos - Music section: the mini player's "more" menu.

 The mini player's row has room for transport-adjacent buttons only. What does not earn a button of its own lives
 here: opening the playing song's album or artist, Cover Flow, and the audio mode (Speaker or Music) with the
 sound settings under it.
 */

import SwiftUI
import RAVEMedia

/// "Go to Album" and "Go to Artist" for the song that is playing. Where the screen has no navigation stack of its
/// own (the library's mini player on visionOS is an ornament) it asks `MusicNavigator`, which the library answers.
struct MusicCurrentGoToItems: View {
    let music: JellyfinMusicSession
    @Environment(\.musicOpen) private var open

    var body: some View {
        if let song = music.current {
            let go: (JellyfinMusicItem) -> Void = open ?? { MusicNavigator.shared.show($0) }
            let artists = song.artistRefs.compactMap { ref in JellyfinMusicItem.artistReference(ref).map { (ref, $0) } }
            if song.albumReference() != nil || !artists.isEmpty {
                Section {
                    if let album = song.albumReference() {
                        Button("Go to Album", systemImage: "square.stack") { go(album) }
                    }
                    ForEach(Array(artists.enumerated()), id: \.offset) { _, pair in
                        Button(artists.count > 1 ? "Go to \(pair.0.name)" : "Go to Artist", systemImage: "music.mic") { go(pair.1) }
                    }
                }
            }
        }
    }
}

struct MusicPlayerMoreMenu: View {
    let music: JellyfinMusicSession
    @State private var showsEQEditor = false
    #if os(macOS) || os(visionOS)
    @OpenWindowProxy private var openWindow
    #endif

    var body: some View {
        Menu {
            MusicCurrentGoToItems(music: music)
            #if os(macOS) || os(visionOS)
            Section {
                Button("Cover Flow", systemImage: "sparkles") { MusicVisualizerView.open(using: openWindow) }
            }
            #endif
            Section("Audio") {
                MusicAudioModeItems(music: music)
                Menu("Sound & Equalizer", systemImage: "slider.horizontal.3") {
                    MusicAudioTuningItems(music: music, showsEQEditor: $showsEQEditor)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
        .help("Go to the album or artist, open Cover Flow, and choose Speaker Mode or Music Mode.")
        .onAppear { AudioEQ.shared.reloadPresets() }
        #if !os(tvOS)
        .sheet(isPresented: $showsEQEditor, onDismiss: { AudioEQ.shared.reloadPresets() }) { AudioEQEditorSheet() }
        #endif
    }
}
