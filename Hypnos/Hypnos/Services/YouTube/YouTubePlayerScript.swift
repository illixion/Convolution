/*
 Hypnos - YouTube's player script: its signature timestamp, and solving its
 stream URL challenges (sideload builds only: `HYPNOS_YOUTUBE`)

 The visionOS client's HLS master needs none of this. The TV client
 (`YouTubeSurround`), which is what lists the 5.1 tracks, answers with plain
 stream URLs whose `n` parameter has to be run through a function in the
 player script first, or googlevideo answers 403 (measured 2026-10-25), and
 it only answers at all when told the script's `signatureTimestamp`. A
 format may also come as a `signatureCipher` whose `s` needs the same
 treatment.

 The script (`base.js`, ~3 MB) is fetched from youtube.com once per player
 version (the id in `iframe_api`) and kept in Caches. yt-dlp's EJS solver
 (`YouTubeSolverScript`) finds and runs the two functions in
 JavaScriptCore: ~1.8 s on an M-series Mac for the first challenge of a
 player version; the parsed player is kept in memory, so later ones are
 quick. When YouTube changes the player in a way the solver can't follow,
 solving fails and surround is simply not offered;
 `scripts/update-youtube-solver.sh` brings in a newer solver.

 **Variants.** One player version is published as several builds (the main
 `base.js`, the TV client's `tv-player-ias.js`, `es6` ones), with the same
 `n` function and the same `signatureTimestamp`. The solver can follow one
 build and not another: player `b485e332` (2026-11-25) threw
 "a.addOnDisposeCallback is not a function" from the main build, in yt-dlp's
 own EJS 0.8.0 under Deno as well, while the TV and es6 builds solved both
 challenges with identical answers. So the TV build, which is what yt-dlp
 pairs with the TV client that lists the 5.1 tracks, is read first, and a
 build the solver can't follow falls through to the next.
 */

#if HYPNOS_YOUTUBE

import DebugTrace
import Foundation
import JavaScriptCore

enum YouTubePlayerScriptError: LocalizedError {
    case noPlayerID
    case noSignatureTimestamp
    case solverFailed(String)

    var errorDescription: String? {
        switch self {
        case .noPlayerID: "YouTube's player version couldn't be found."
        case .noSignatureTimestamp: "YouTube's player script has no signature timestamp."
        case .solverFailed(let reason): "YouTube's stream challenge couldn't be solved: \(reason)"
        }
    }
}

actor YouTubePlayerScript {
    static let shared = YouTubePlayerScript()

    struct Player: Sendable {
        let id: String
        let source: String
        let signatureTimestamp: Int
        /// Which of `variants` `source` is.
        var variant = 0
    }

    /// The builds of one player version, in the order they are tried.
    private static let variants = [
        "tv-player-ias.vflset/tv-player-ias.js",
        "player_es6.vflset/en_US/base.js",
        "player_ias.vflset/en_US/base.js",
    ]

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    private var current: (player: Player, checked: Date)?
    /// The solver's parsed form of one build of `current`, which later solves start from.
    private var preprocessed: (key: String, code: String)?
    /// The build that solved last, tried first for the same player version.
    private var solvedBy: (id: String, variant: Int)?

    private static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15"

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("YouTubePlayer", isDirectory: true)
    }

    /// The player version YouTube serves now (checked hourly), its script
    /// from the cache or youtube.com.
    func player() async throws -> Player {
        if let current, Date().timeIntervalSince(current.checked) < 3600 { return current.player }
        try YouTubeConsent.require()
        let api = try await text(at: URL(string: "https://www.youtube.com/iframe_api")!)
        guard let match = api.firstMatch(of: #/player\\?\/([0-9a-fA-F]{8})\\?\//#) else {
            throw YouTubePlayerScriptError.noPlayerID
        }
        let id = String(match.1)
        if let current, current.player.id == id {
            self.current = (current.player, Date())
            return current.player
        }
        var failure: Error = YouTubePlayerScriptError.noSignatureTimestamp
        for variant in Self.variants.indices {
            do {
                let source = try await script(id: id, variant: variant)
                guard let stamp = source.firstMatch(of: #/(?:signatureTimestamp|sts)\s*:\s*(\d{5})/#),
                      let timestamp = Int(stamp.1) else { throw YouTubePlayerScriptError.noSignatureTimestamp }
                let player = Player(id: id, source: source, signatureTimestamp: timestamp, variant: variant)
                current = (player, Date())
                AppLogger.youtube.info("Player script \(id, privacy: .public) (\(Self.variants[variant].prefix(14), privacy: .public)): \(source.utf8.count / 1024, privacy: .public) KB, signature timestamp \(timestamp, privacy: .public)")
                return player
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// One build of player `id`, from the cache or youtube.com. A new player
    /// version clears the cache of the old one's.
    private func script(id: String, variant: Int) async throws -> String {
        let directory = Self.cacheDirectory
        let file = directory.appendingPathComponent("\(id)-\(variant).js")
        if let cached = try? String(contentsOf: file, encoding: .utf8) { return cached }
        let source = try await text(at: URL(string: "https://www.youtube.com/s/player/\(id)/\(Self.variants[variant])")!)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for old in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !old.hasPrefix("\(id)-") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(old))
        }
        try? source.write(to: file, atomically: true, encoding: .utf8)
        return source
    }

    /// Each challenge's answer, for `n` challenges and signature (`sig`) ones.
    /// A build the solver can't follow falls through to the next one.
    func solve(n: [String], signatures: [String] = [], for player: Player) async throws -> (n: [String: String], signatures: [String: String]) {
        var requests: [[String: Any]] = []
        if !n.isEmpty { requests.append(["type": "n", "challenges": n]) }
        if !signatures.isEmpty { requests.append(["type": "sig", "challenges": signatures]) }
        guard !requests.isEmpty else { return ([:], [:]) }

        let first = solvedBy.flatMap { $0.id == player.id ? $0.variant : nil } ?? player.variant
        var failure: Error = YouTubePlayerScriptError.solverFailed("no player build")
        for variant in [first] + Self.variants.indices.filter({ $0 != first }) {
            do {
                let source = variant == player.variant ? player.source : try await script(id: player.id, variant: variant)
                let answers = try solve(requests, count: n.count + signatures.count, source: source, key: "\(player.id)-\(variant)")
                solvedBy = (player.id, variant)
                return answers
            } catch {
                if error is CancellationError { throw error }
                AppLogger.youtube.error("Player build \(variant, privacy: .public) of \(player.id, privacy: .public) can't be solved: \(error.localizedDescription, privacy: .public)")
                failure = error
            }
        }
        throw failure
    }

    private func solve(_ requests: [[String: Any]], count: Int, source: String, key: String) throws -> (n: [String: String], signatures: [String: String]) {
        let start = Date()
        let context = JSContext()!
        var thrown: String?
        context.exceptionHandler = { _, exception in thrown = exception?.toString() }
        context.evaluateScript(YouTubeSolverScript.lib)
        context.evaluateScript("Object.assign(globalThis, lib);")
        context.evaluateScript(YouTubeSolverScript.core)
        if let thrown { throw YouTubePlayerScriptError.solverFailed("loading the solver: \(thrown)") }

        var input: [String: Any] = ["requests": requests]
        if let preprocessed, preprocessed.key == key {
            input["type"] = "preprocessed"
            input["preprocessed_player"] = preprocessed.code
        } else {
            input["type"] = "player"
            input["player"] = source
            input["output_preprocessed"] = true
        }
        let output = context.objectForKeyedSubscript("jsc").call(withArguments: [input])
        if let thrown { throw YouTubePlayerScriptError.solverFailed(thrown) }
        guard let result = output?.toDictionary(), result["type"] as? String == "result",
              let responses = result["responses"] as? [[String: Any]] else {
            throw YouTubePlayerScriptError.solverFailed("no result")
        }
        if let code = result["preprocessed_player"] as? String { preprocessed = (key, code) }

        var answers: (n: [String: String], signatures: [String: String]) = ([:], [:])
        for (request, response) in zip(requests, responses) {
            guard response["type"] as? String == "result", let data = response["data"] as? [String: String] else {
                throw YouTubePlayerScriptError.solverFailed(response["error"] as? String ?? "\(request["type"] ?? "?") failed")
            }
            if request["type"] as? String == "n" { answers.n = data } else { answers.signatures = data }
        }
        AppLogger.youtube.info("Solved \(count, privacy: .public) stream challenge(s) in \(Date().timeIntervalSince(start), format: .fixed(precision: 2), privacy: .public) s")
        return answers
    }

    private func text(at url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw YouTubeInnertubeError.badResponse(http.statusCode)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

#endif
