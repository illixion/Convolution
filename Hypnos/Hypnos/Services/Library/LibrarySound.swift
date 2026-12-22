/*
 Hypnos - Library feature: the sound of a title

 A Quality level is the picture's bitrate; the sound is its own choice
 (`LibraryAudioPreference`: Settings, the detail page, the player), decided by
 the rules the Quest app shares (`LibraryAudioPlanner` in RAVEMediaCore). This
 is the Apple half: what AVFoundation plays, what a Jellyfin stream is asked
 for, whether the title's object audio plays, what the link has carried, and
 the words for each.

 By default the sound is the title's own, untouched, or converted without loss;
 object audio plays where the server has it. It is made smaller only when the
 connection can't carry it beside the picture, to 5.1 and then stereo, and the
 player says so.
 */

import DebugTrace
import Foundation
import RAVEFilm
import RAVEUI
import os

extension LibraryAudioPreference {
    /// The saved choice (in this install's own store, so a hosted copy keeps its own).
    static var preferred: LibraryAudioPreference {
        get { HypnosDefaults.store.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .automatic }
        set { HypnosDefaults.store.set(newValue.rawValue, forKey: defaultsKey) }
    }

    var localizedTitle: String {
        switch self {
        case .automatic: String(localized: "Automatic", comment: "Sound format choice: the best the title has")
        case .objectAudio: String(localized: "Object Audio", comment: "Sound format choice: sound objects placed around the listener")
        case .lossless: String(localized: "Lossless", comment: "Sound format choice")
        case .compressed: String(localized: "Compressed", comment: "Sound format choice: a smaller lossy version")
        case .surround: String(localized: "5.1 Surround", comment: "Sound format choice: a plain six channel mix")
        }
    }

    var localizedDetail: String {
        switch self {
        case .automatic: String(localized: "The best the title has, made smaller only if the connection needs it", comment: "Sound format choice: what Automatic means")
        case .objectAudio: String(localized: "The title's object audio, placed around you", comment: "Sound format choice: what Object Audio means")
        case .lossless: String(localized: "A lossless track, with nothing lost", comment: "Sound format choice: what Lossless means")
        case .compressed: String(localized: "A smaller version, to save bandwidth", comment: "Sound format choice: what Compressed means")
        case .surround: String(localized: "A plain six-channel mix", comment: "Sound format choice: what 5.1 Surround means")
        }
    }
}

extension LibraryAudioPreferenceReason {
    var localizedText: String {
        switch self {
        case .noObjectRenderer: String(localized: "This device can't place object audio", comment: "Why the chosen sound format isn't playing")
        case .noObjects: String(localized: "This title has no object audio", comment: "Why the chosen sound format isn't playing")
        case .noObjectServer: String(localized: "The server can't send this title's object audio", comment: "Why the chosen sound format isn't playing")
        case .sourceLossy: String(localized: "This title has no lossless sound", comment: "Why the chosen sound format isn't playing")
        case .sourceStereo: String(localized: "This title's sound has fewer than six channels", comment: "Why the chosen sound format isn't playing")
        case .noDecoder: String(localized: "This device can't play this title's lossless sound", comment: "Why the chosen sound format isn't playing")
        case .trackPicked: String(localized: "The chosen audio track can't do this", comment: "Why the chosen sound format isn't playing")
        case .network: String(localized: "The connection is too slow for it", comment: "Why the chosen sound format isn't playing")
        }
    }
}

/// What a server stream's sound was made into: for a slow connection, or with
/// one of the two lowest Quality levels before the link has been measured.
/// Kept on the stream's URL, so a renewed or restored window still says so.
struct LibrarySoundStep: Equatable, Sendable {
    enum Form: String, Sendable { case surround, stereo, compressed }

    var form: Form
    var isForLevel = false

    static let queryName = "hypnosSoundStep"
    private static let levelSuffix = "-level"
    /// Marks a server stream taken for the chosen Sound format alone, with the
    /// picture copied: the file itself would have played.
    static let forSoundQueryName = "hypnosForSound"

    static func isForSound(_ url: URL) -> Bool {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == forSoundQueryName } == true
    }

    init(form: Form, isForLevel: Bool = false) {
        self.form = form
        self.isForLevel = isForLevel
    }

    init?(stream url: URL) {
        guard var value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == Self.queryName })?.value else { return nil }
        isForLevel = value.hasSuffix(Self.levelSuffix)
        if isForLevel { value.removeLast(Self.levelSuffix.count) }
        guard let form = Form(rawValue: value) else { return nil }
        self.form = form
    }

    var queryItem: URLQueryItem {
        URLQueryItem(name: Self.queryName, value: form.rawValue + (isForLevel ? Self.levelSuffix : ""))
    }

    var notice: String {
        switch (form, isForLevel) {
        case (.surround, false): String(localized: "Sound lowered to 5.1 for the slow connection", comment: "Player notice")
        case (.stereo, false): String(localized: "Sound lowered to stereo for the slow connection", comment: "Player notice")
        case (.compressed, false): String(localized: "Sound compressed for the slow connection", comment: "Player notice")
        case (.surround, true): String(localized: "Sound lowered to 5.1 with this low quality", comment: "Player notice")
        case (.stereo, true): String(localized: "Sound lowered to stereo with this low quality", comment: "Player notice")
        case (.compressed, true): String(localized: "Sound compressed with this low quality", comment: "Player notice")
        }
    }
}

/// The sound one Jellyfin stream is asked for.
struct LibraryStreamSound: Sendable, Equatable {
    var stream: LibraryAudioStream
    /// What the server converts it to; nil sends it as it is.
    var target: LibraryAudioTarget?
    var step: LibrarySoundStep?

    /// What it costs, bits a second.
    var bitrate: Int { LibraryAudioPlanner.sentBitrate(stream, target: target) }

    /// The stream parameters that ask for exactly this.
    var query: [URLQueryItem] {
        var items = [URLQueryItem(name: "AudioStreamIndex", value: String(stream.index))]
        if let target {
            items += [
                URLQueryItem(name: "AudioCodec", value: target.codec),
                URLQueryItem(name: "AllowAudioStreamCopy", value: "false"),
                URLQueryItem(name: "TranscodingMaxAudioChannels", value: String(target.channels)),
                URLQueryItem(name: "MaxAudioChannels", value: String(target.channels)),
            ]
            if let bitrate = target.bitrate { items.append(URLQueryItem(name: "AudioBitrate", value: String(bitrate))) }
        } else {
            items += [
                URLQueryItem(name: "AudioCodec", value: stream.codec.lowercased()),
                URLQueryItem(name: "AllowAudioStreamCopy", value: "true"),
            ]
        }
        if let step { items.append(step.queryItem) }
        return items
    }
}

enum LibrarySoundPlanner {
    /// What AVFoundation plays out of a server's stream or a file.
    static let decoders: [LibraryAudioDecoder] = [
        .init(codec: "aac", maxChannels: 8), .init(codec: "ac3", maxChannels: 6), .init(codec: "eac3", maxChannels: 8),
        .init(codec: "mp3", maxChannels: 2), .init(codec: "flac", maxChannels: 8), .init(codec: "alac", maxChannels: 8),
        .init(codec: "pcm", maxChannels: 8),
    ]

    /// The shared plan for a title's sound, as a server stream sends it.
    private static func shared(_ streams: [LibraryAudioStream], preference: LibraryAudioPreference, index: Int?,
                               quality: LibraryStreamQuality, videoBitrate: Int, linkBitrate: Int?,
                               objects: LibraryObjectSupport = .unrendered) -> LibraryAudioPlan? {
        LibraryAudioPlanner.plan(streams, preference: preference, index: index, quality: quality,
                                 linkBitrate: linkBitrate, decoders: decoders, objects: objects) { track, form, _ in
            (LibraryAudioPlanner.serverTarget(track, form: form, decoders: decoders), videoBitrate)
        }
    }

    /// The sound to ask a server stream for, at `quality` (the original's when
    /// the stream copies the picture). `besideObjects`: the player plays the
    /// title's object audio, so the stream's own sound is silent and sent small.
    static func stream(_ streams: [LibraryAudioStream], preference: LibraryAudioPreference, index: Int?,
                       quality: LibraryStreamQuality, videoBitrate: Int, linkBitrate: Int?,
                       besideObjects: Bool) -> LibraryStreamSound? {
        if besideObjects {
            guard let track = LibraryAudioPlanner.select(streams, index: index) else { return nil }
            return LibraryStreamSound(stream: track, target: LibraryAudioPlanner.serverTarget(
                track, form: .ceiling(LibraryAudioPlanner.surroundCeiling), decoders: decoders))
        }
        guard let plan = shared(streams, preference: preference, index: index, quality: quality,
                                videoBitrate: videoBitrate, linkBitrate: linkBitrate) else { return nil }
        var sound = LibraryStreamSound(stream: plan.stream, target: plan.target)
        if plan.isReducedForNetwork {
            let channels = plan.target?.channels ?? plan.stream.channels
            let form: LibrarySoundStep.Form = channels > 2 ? .surround : plan.stream.channels > 2 ? .stereo : .compressed
            sound.step = LibrarySoundStep(form: form, isForLevel: linkBitrate == nil)
        }
        return sound
    }

    /// Whether the file itself, played as it is (directly, or repackaged on the
    /// device), gives the sound asked for: its default track, unconverted.
    /// Automatic always does: it plays the file as before. So does a choice the
    /// title can't meet, which falls back to Automatic.
    static func fileSuffices(_ streams: [LibraryAudioStream], preference: LibraryAudioPreference, index: Int?) -> Bool {
        guard preference != .automatic,
              let plan = shared(streams, preference: preference, index: index, quality: .original,
                                videoBitrate: 0, linkBitrate: nil), plan.reason == nil else { return true }
        return plan.target == nil && plan.stream.index == LibraryAudioPlanner.select(streams, index: nil)?.index
    }

    /// Why the chosen format isn't what plays for this title, or nil.
    /// `objects`: whether the server has this title's object audio.
    static func reason(_ preference: LibraryAudioPreference, streams: [LibraryAudioStream], index: Int? = nil,
                       hasObjectAudio: Bool) -> LibraryAudioPreferenceReason? {
        guard !streams.isEmpty else { return nil }
        // Lossy objects count as the answer to Lossless only when there is nothing lossless instead.
        if preference == .lossless, hasObjectAudio, playsObjects(preference, streams: streams) {
            return objectsAreLossless(streams) ? nil : .sourceLossy
        }
        if preference == .automatic { return nil }
        return shared(streams, preference: preference, index: index, quality: .original, videoBitrate: 0,
                      linkBitrate: nil, objects: .server(hasObjects: hasObjectAudio))?.reason
    }

    /// Whether the title's object audio comes from a lossless track. A server
    /// that doesn't name objects is taken at its TrueHD.
    static func objectsAreLossless(_ streams: [LibraryAudioStream]) -> Bool {
        let objects = streams.filter(\.carriesObjects)
        return objects.isEmpty ? streams.contains { $0.codec.lowercased() == "truehd" } : objects.contains(where: \.isLossless)
    }

    /// Whether the title's object audio is what should play, given the chosen
    /// format and what the link has carried. A link too slow for the picture
    /// beside it takes the objects first: the stream's 5.1 or stereo plays.
    static func playsObjects(_ preference: LibraryAudioPreference, streams: [LibraryAudioStream],
                             quality: LibraryStreamQuality = .original, videoBitrate: Int = 0,
                             linkBitrate: Int? = nil) -> Bool {
        switch preference {
        case .compressed, .surround: return false
        case .lossless:
            if !objectsAreLossless(streams), streams.contains(where: \.isLossless) { return false }
        case .automatic, .objectAudio: break
        }
        guard let linkBitrate else { return true }
        return LibraryAudioPlanner.ceiling(quality: quality, preference: preference, linkBitrate: linkBitrate,
                                           sound: LibraryAudioPlanner.surroundCeiling, video: videoBitrate) == nil
    }
}

/// What the link to the server has carried, kept until the network changes or
/// ten minutes pass: what decides whether the sound has to give way. Measured
/// apart from the playing stream (`JellyfinLibrary.measureLink`), since a
/// player counts the time a server spends encoding as download time.
enum LinkThroughput {
    private struct Measurement {
        var bitrate: Int
        var generation: Int
        var date: Date
    }

    private static let state = OSAllocatedUnfairLock<Measurement?>(initialState: nil)

    /// Bits a second, or nil until something was measured on this network.
    static var current: Int? {
        let generation = NetworkCost.shared.link.generation
        return state.withLock { value in
            value.flatMap { $0.generation == generation && $0.date.timeIntervalSinceNow > -600 ? $0.bitrate : nil }
        }
    }

    static func note(_ bitrate: Int) {
        guard bitrate > 0 else { return }
        let measurement = Measurement(bitrate: bitrate, generation: NetworkCost.shared.link.generation, date: Date())
        state.withLock { $0 = measurement }
    }

    static func forget() {
        state.withLock { $0 = nil }
    }
}

/// One timed download: the bytes and the time from the first of them.
final class LinkProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Progress {
        var received = 0
        var firstAt: Date?
        var lastAt: Date?
    }

    private let progress = OSAllocatedUnfairLock(initialState: Progress())
    private let done = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)

    /// Bits a second `request` comes in at, over at most `seconds`; nil when
    /// the server refused it.
    static func bitrate(of request: URLRequest, seconds: Double) async -> Int? {
        let probe = LinkProbe()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = seconds
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        let started = Date()
        await withCheckedContinuation { continuation in
            probe.done.withLock { $0 = continuation }
            task.resume()
        }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 200 { return nil }
        let result = probe.progress.withLock { $0 }
        guard result.received > 0, let first = result.firstAt, let last = result.lastAt else {
            // Nothing in all that time: as poor as a link gets. Anything quicker was an error.
            return Date().timeIntervalSince(started) >= seconds - 0.5 ? 64_000 : nil
        }
        // A download that arrives in one piece has no span of its own to time.
        let span = max(last.timeIntervalSince(first), 0.02)
        return Int(Double(result.received) * 8 / span)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        progress.withLock {
            let now = Date()
            if $0.firstAt == nil { $0.firstAt = now }
            $0.lastAt = now
            $0.received += data.count
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        done.withLock { continuation in
            continuation?.resume()
            continuation = nil
        }
    }
}
