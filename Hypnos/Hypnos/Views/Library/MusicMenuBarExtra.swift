/*
 Hypnos - Music on the Mac: the menu-bar remote.

 What a Mac owes a music player and nothing else gives it: a place in the menu bar that follows the one
 `JellyfinMusicSession`, so a Mac that is only driving a Vision Pro or an Apple TV (the output picker's "Playing on")
 still has the song, the transport, the volume and a way to switch device without a window. It is there while
 something is playing or being controlled, and away otherwise, so it never sits in the bar doing nothing.
 "Show in Menu Bar" in the Music menu turns it off.
 */

#if os(macOS)

import SwiftUI

struct MusicMenuBarExtraContent: View {
    @State private var music = JellyfinMusicSession.shared
    @State private var scrubbing: Double?
    @OpenWindowProxy private var openWindow

    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current = music.current {
                HStack(spacing: 12) {
                    MusicArtwork(item: current, music: music, maxWidth: 160)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(current.Name).font(.headline).lineLimit(1)
                        Text(current.songArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        if let album = current.Album {
                            Text(album).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                progress
                transport
                volume
            } else {
                Text(music.isRemote ? "Nothing is playing on \(music.remoteTargetName ?? "the other device")." : "Nothing is playing.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                MusicOutputPickerButton()
                Spacer()
                Button("Mini Player") { openWindow(id: MusicMiniPlayerWindowView.windowID) }
                Button("Library") { MusicNavigator.shared.revealLibrary(openWindow: openWindow) }
            }
            .buttonStyle(.link)
        }
        .padding(14)
        .frame(width: Self.width)
        .animation(.smooth(duration: 0.3), value: music.current?.id)
    }

    private var progress: some View {
        VStack(spacing: 2) {
            Slider(value: Binding(get: { scrubbing ?? min(music.currentTime, max(music.duration, 1)) },
                                  set: { scrubbing = $0 }),
                   in: 0...max(music.duration, 1)) { editing in
                if !editing, let target = scrubbing { music.seek(to: target); scrubbing = nil }
            }
            .controlSize(.small)
            HStack {
                Text(Self.clock(scrubbing ?? music.currentTime))
                Spacer()
                Text("-" + Self.clock(max(0, music.duration - (scrubbing ?? music.currentTime))))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack(spacing: 22) {
            Button { music.toggleShuffle() } label: { Image(systemName: "shuffle") }
                .foregroundStyle(music.isShuffled ? Color.accentColor : .secondary)
                .accessibilityLabel("Shuffle")
            Button { music.previous() } label: { Image(systemName: "backward.fill") }
                .accessibilityLabel("Previous")
            Button { music.toggle() } label: { Image(systemName: music.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                .accessibilityLabel(music.isPlaying ? "Pause" : "Play")
            Button { music.next() } label: { Image(systemName: "forward.fill") }
                .accessibilityLabel("Next")
            Button { music.toggleRepeat() } label: {
                Image(systemName: music.repeatMode == .one ? "repeat.1" : "repeat")
            }
            .foregroundStyle(music.repeatMode == .off ? Color.secondary : Color.accentColor)
            .accessibilityLabel("Repeat")
        }
        .buttonStyle(.plain)
        .font(.body)
        .frame(maxWidth: .infinity)
    }

    private var volume: some View {
        HStack(spacing: 8) {
            Button { music.toggleMute() } label: { Image(systemName: music.isMuted ? "speaker.slash.fill" : "speaker.fill") }
                .buttonStyle(.plain)
                .accessibilityLabel(music.isMuted ? "Unmute" : "Mute")
            Slider(value: Binding(get: { music.volume }, set: { music.setVolume($0) }), in: 0...1)
                .controlSize(.small)
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// The menu-bar item's icon: the playing state, or the other device it is driving.
struct MusicMenuBarExtraLabel: View {
    @State private var music = JellyfinMusicSession.shared

    var body: some View {
        if music.isRemote {
            Image(systemName: music.remoteTargetSymbol ?? "hifispeaker.fill")
        } else {
            Image(systemName: music.isPlaying ? "play.circle.fill" : "music.note")
        }
    }
}

enum MusicMenuBarExtraPreference {
    static let key = "jellyfinMusic.menuBarExtra"
}

#endif
