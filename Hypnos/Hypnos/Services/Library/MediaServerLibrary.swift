/*
 Hypnos - Library feature: server-agnostic protocol

 The Library UI (home/detail/season/episode screens, shared across all four
 platforms) is written entirely against this protocol, never against
 Jellyfin's REST shape directly. `JellyfinLibrary` is the only conformer
 today; a second media server plugs in by writing another one and nothing
 under Views/Library needs to change.
 */

import Foundation
import RAVEUI

/// How to reach and authenticate with a media server, independent of the
/// Library protocol itself — a `MediaServerLibrary` is handed one of these
/// (or holds its own) rather than baking in `FilmSession`'s UserDefaults
/// reads directly, so it stays testable without touching real storage.
protocol MediaServerConnection: Sendable {
    var baseURL: URL { get }
}

/// Where playback should route an item to. Decided by asking the server
/// (Jellyfin: the Atmos Objects plugin's per-item state) rather than by
/// file extension, since the same title can exist with or without an Atmos
/// mux depending on the source the owner ripped.
enum PlaybackRoute: Sendable {
    /// RAVEFilm's `FilmPlayer`, via the Atmos Objects plugin (video segments
    /// + object audio). Used when the plugin reports object audio for this
    /// item.
    case atmosFilmPlayer
    /// The app's generic video player. `direct` streams the source
    /// natively-playable codec as-is; `transcode` asks the server for an
    /// HLS stream (Jellyfin's `main.m3u8`, video copied when the codec
    /// allows) because
    /// `NativeVideoDecodeProbe` can't decode it directly.
    case genericPlayer(GenericPlaybackPlan)
}

struct GenericPlaybackPlan: Sendable {
    enum Method: Sendable { case direct, transcode }
    var method: Method
    var streamURL: URL
    /// Seconds to resume from, if the item has a saved position.
    var resumeSeconds: Double?
    /// The capped level this stream was built at; nil is the original.
    var quality: LibraryStreamQuality? = nil
    /// The file's own bitrate, when the server knows it.
    var sourceBitrate: Int? = nil
    /// A natively decodable transcode of a stream only WebKit can play (a
    /// WebM original), kept in reserve for what needs AVFoundation: AI 3D.
    var transcodeURL: URL? = nil
}

/// One audio stream of a Library title's file.
struct LibraryAudioTrack: Sendable, Hashable, Identifiable {
    /// The stream's index in the file, as the server numbers it.
    var index: Int
    var language: String?
    var title: String?
    /// The server's own description ("English - Dolby Digital - 5.1 - Default").
    var displayTitle: String?
    var codec: String?
    var channels: Int?
    var isDefault: Bool

    var id: Int { index }

    /// "English · 5.1", "Commentary", "Track 3": the language, else the
    /// stream's title, with the channel layout.
    var menuTitle: String {
        let language = language.flatMap { code in
            Locale.current.localizedString(forLanguageCode: code)
        }
        let titled = title.flatMap { $0.isEmpty || $0 == language ? nil : $0 }
        let named = [language, titled].compactMap { $0 }.joined(separator: ", ")
        // The codec, not the server's description, which names brands.
        let codecName: String? = switch codec?.lowercased() {
        case "truehd": "TrueHD"
        case "eac3": "E-AC-3"
        case "ac3": "AC-3"
        case let other?: other.uppercased()
        case nil: nil
        }
        let name = !named.isEmpty ? named
            : codecName ?? String(localized: "Track \(index)", comment: "An audio track with no name or language; the argument is its number")
        let layout: String? = switch channels {
        case 1: String(localized: "Mono", comment: "Audio channel layout")
        case 2: String(localized: "Stereo", comment: "Audio channel layout")
        case 6: "5.1"
        case 8: "7.1"
        case let count?: String(localized: "\(count) channels", comment: "Audio channel layout")
        case nil: nil
        }
        return [name, layout].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A Library title's own picture, as the server describes its file.
struct LibrarySourcePicture: Sendable, Equatable {
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var bitrate: Int?
    /// What the file's video is in dynamic range, as the server read it.
    var range: VideoSourceRange? = nil
    /// "hevc", "h264", "av1".
    var videoCodec: String? = nil
    /// "Main 10".
    var videoProfile: String? = nil
    var bitDepth: Int? = nil
    /// "mkv", or ffprobe's list for the MP4 family.
    var container: String? = nil
    /// The video's own bitrate, when the server says it apart from the file's.
    var videoBitrate: Int? = nil
    /// The file's audio streams.
    var audio: [LibraryAudioStream] = []

    /// "1080p", "4K": the picture's class (a 1920×800 film is 1080p), nil
    /// when the server didn't say.
    var classLabel: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let picture = LibraryStreamQuality.pictureClass(width: width, height: height)
        return picture == 2160 ? "4K" : "\(picture)p"
    }
}

/// What a server's encoder is doing for one play (Jellyfin's
/// TranscodingInfo): copying the video and the audio (a remux) or
/// converting them, and the reasons it gave ("ContainerNotSupported",
/// "AudioCodecNotSupported").
struct LibraryTranscodeInfo: Sendable, Equatable {
    var isVideoDirect: Bool
    var isAudioDirect: Bool
    var videoCodec: String?
    var audioCodec: String?
    var container: String?
    var bitrate: Int?
    var width: Int?
    var height: Int?
    var audioChannels: Int?
    var reasons: [String]
    var hardwareAcceleration: String?

    /// "container not supported, audio codec not supported": the server's
    /// reasons in words.
    var reasonsText: String? {
        let words = reasons.map(Self.words)
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }

    /// "AudioCodecNotSupported" → "audio codec not supported".
    static func words(_ reason: String) -> String {
        var out = ""
        var previous: Character?
        for character in reason {
            if character.isUppercase, let previous, previous.isLowercase || previous.isNumber {
                out.append(" ")
            }
            out.append(character)
            previous = character
        }
        return out.lowercased()
    }
}

/// start/progress/stop calls a player makes as it plays an item, so the
/// server's watch-progress state (and, in turn, Continue Watching / Next
/// Up) stays in sync. Both FilmPlayer and the generic player report through
/// the same seam (see the feature plan's "Progress sync").
protocol PlaybackProgressReporting: Sendable {
    func reportPlaybackStarted(itemId: String, positionSeconds: Double) async
    func reportPlaybackProgress(itemId: String, positionSeconds: Double, isPaused: Bool) async
    func reportPlaybackStopped(itemId: String, positionSeconds: Double) async
}

/// Everything the Library UI needs from a media server: browsing, detail,
/// artwork, search, playback routing, and progress/favorite/played state.
protocol MediaServerLibrary: PlaybackProgressReporting {
    /// Home screen: featured picks + shelves (Continue Watching, Next Up,
    /// Recently Added Movies/Shows, per-genre, collections).
    func home() async throws -> LibraryHome

    /// Full detail for one item (movie, series, season or episode).
    func item(id: String) async throws -> LibraryItem

    /// A series' seasons, in order.
    func seasons(seriesId: String) async throws -> [LibraryItem]

    /// A season's episodes, in order.
    func episodes(seasonId: String) async throws -> [LibraryItem]

    /// The episode a series' Play button should start: the next unwatched
    /// one after the last watched (or the in-progress one), else the first.
    /// Nil for a series with no episodes.
    func nextUp(seriesId: String) async throws -> LibraryItem?

    /// The episode after `episode` in airing order, crossing into the next
    /// season; nil after the last one. Drives autoplay of the next episode.
    func episode(after episode: LibraryItem) async throws -> LibraryItem?

    /// "More Like This" for a given item.
    func similar(itemId: String) async throws -> [LibraryItem]

    /// Free-text search across movies and series, optionally narrowed to one
    /// kind and genre.
    func search(_ term: String, kind: LibraryItemKind?, genre: String?) async throws -> [LibraryItem]

    /// A page of the library, browsed rather than searched: `kind` nil lists
    /// movies and shows together; `genre` narrows to one genre. `startIndex`/
    /// `limit` are the server's own pagination params; a returned count under
    /// `limit` means there is no next page.
    func browse(kind: LibraryItemKind?, genre: String?, sort: LibraryBrowseSort,
                startIndex: Int, limit: Int) async throws -> [LibraryItem]

    /// Genres of the library's movies and/or shows, A to Z.
    func browseGenres(kind: LibraryItemKind?) async throws -> [String]

    /// Where each letter starts in title order, for the A-Z jump.
    func browseLetterIndex(kind: LibraryItemKind?, genre: String?) async throws -> LibraryLetterIndex

    /// A URL for one item's artwork at the requested kind/size. Nil if the
    /// item has no image of that kind.
    func imageURL(item: LibraryItem, kind: LibraryImageKind, size: LibraryImageSize) -> URL?

    /// Decides how `item` should be played (see `PlaybackRoute`).
    func playbackRoute(for item: LibraryItem, quality: LibraryStreamQuality) async throws -> PlaybackRoute

    /// The subtitle streams `itemId` offers, text and image alike.
    func subtitleTracks(itemId: String) async throws -> [LibrarySubtitleTrack]

    /// One text subtitle stream as WebVTT, whatever its original format
    /// (the server converts SubRip, ASS and embedded text tracks).
    func subtitleData(itemId: String, track: LibrarySubtitleTrack) async throws -> Data

    /// An embedded text stream as WebVTT from `startSeconds` on, arriving as
    /// the server reads the file, so the cues at the playhead come at once
    /// rather than after the whole file has been read. Nil when the server
    /// can't (the track isn't embedded text, or it's a download).
    func subtitleStream(itemId: String, track: LibrarySubtitleTrack,
                        from startSeconds: Double) -> AsyncThrowingStream<SubtitleStreamChunk, Error>?

    /// The intro, credits and other skippable stretches of `itemId`, in
    /// order; empty when the server knows of none.
    func mediaSegments(itemId: String) async throws -> [LibraryMediaSegment]

    /// Preview frames for the scrubber, when the server cut them for `itemId`.
    func scrubSprites(itemId: String) async -> RAVEScrubSprites?

    func setPlayed(itemId: String, played: Bool) async throws
    func setFavorite(itemId: String, favorite: Bool) async throws
}

/// What a streamed subtitle track has delivered so far.
struct SubtitleStreamChunk: Sendable {
    /// Everything received, cut at the last whole cue.
    var data: Data
    /// The server sent the whole track (it had kept it from an earlier
    /// run), whatever the start asked for.
    var isWholeTrack: Bool
    /// The last chunk: the stream reached the end of the file.
    var isFinished: Bool
}

extension MediaServerLibrary {
    func browse(kind: LibraryItemKind?, startIndex: Int, limit: Int) async throws -> [LibraryItem] {
        try await browse(kind: kind, genre: nil, sort: .title, startIndex: startIndex, limit: limit)
    }

    func search(_ term: String) async throws -> [LibraryItem] {
        try await search(term, kind: nil, genre: nil)
    }

    func scrubSprites(itemId: String) async -> RAVEScrubSprites? { nil }

    /// The route at the saved quality preference.
    func playbackRoute(for item: LibraryItem) async throws -> PlaybackRoute {
        try await playbackRoute(for: item, quality: .preferred)
    }
}
