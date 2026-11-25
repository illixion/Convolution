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

 **Why the main build threw** (found 2026-11-25): the solver keeps the player's
 top-level declarations and assignments and drops its bare call statements,
 then runs what is left. The main build has `g.z(QD,g.Q);` (QD inherits from
 the base class: a bare call, dropped) followed by `var Pxb=new QD,…` (a
 declaration, kept), so the instance is built from a class that never got its
 parent's methods and its constructor throws, which aborts the whole run.
 The TV and es6 builds have no such top-level instance. Any build can grow
 one, so a failed build is tried again in **tolerant mode**
 (`tolerantShim`): each statement the solver kept runs under its own
 `try/catch`, so a start-up statement that can't run is skipped and the
 function that is wanted still comes out (the main build then solves with the
 same answers, the one `new QD` swallowed). It is the second try for a build,
 never the first.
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

    /// Makes the solver's last step, generating the player's code from its syntax tree,
    /// wrap the statements of the player function that call or construct something in
    /// `try/catch` first (see the header; 650 of 14,000 in the main build).
    /// Wrapping the tree costs nothing the solver wasn't doing; a second parse of the
    /// generated code took twice as long as the whole solve on a JIT-less engine. The
    /// wrapped code stays the solver's `preprocessed_player`, so later solves start from it.
    /// Needs `astring` as a global, as the solver does.
    private static let tolerantShim = ##"""
    (function () {
      // Whether running the statement calls or constructs something outside a function body,
      // which is what can throw at start-up; plain assignments of functions can't.
      function risky(node) {
        if (!node || typeof node !== "object") return false;
        if (Array.isArray(node)) return node.some(risky);
        switch (node.type) {
          case "FunctionExpression": case "ArrowFunctionExpression": case "FunctionDeclaration": return false;
          case "CallExpression": case "NewExpression": case "TaggedTemplateExpression": return true;
        }
        for (const key in node) { if (key !== "type" && risky(node[key])) return true; }
        return false;
      }
      function wrap(list) {
        return list.map(function (st) {
          const keep = st.type === "FunctionDeclaration" ||
            (st.type === "VariableDeclaration" && st.kind !== "var") ||
            (st.type === "ExpressionStatement" && st.expression.type === "Literal");
          if (keep || !risky(st)) return st;
          return { type: "TryStatement", block: { type: "BlockStatement", body: [st] }, finalizer: null,
            handler: { type: "CatchClause", param: { type: "Identifier", name: "_e" }, body: { type: "BlockStatement", body: [
              { type: "ExpressionStatement", expression: { type: "CallExpression", optional: false,
                callee: { type: "MemberExpression", computed: false, optional: false,
                  object: { type: "Identifier", name: "__swallowed" }, property: { type: "Identifier", name: "push" } },
                arguments: [{ type: "CallExpression", optional: false, callee: { type: "Identifier", name: "String" },
                  arguments: [{ type: "Identifier", name: "_e" }] }] } }] } } };
        });
      }
      function playerFunction(program) {
        for (const st of program.body) {
          if (st.type !== "ExpressionStatement" || st.expression.type !== "CallExpression") continue;
          const callee = st.expression.callee;
          if (callee.type === "FunctionExpression") return callee;
          if (callee.type === "MemberExpression" && callee.object.type === "FunctionExpression") return callee.object;
        }
        return null;
      }
      const generate = astring.generate;
      astring.generate = function (node, options) {
        if (node && node.type === "Program") {
          const fn = playerFunction(node);
          if (fn) fn.body.body = wrap(fn.body.body);
        }
        return generate.call(this, node, options);
      };
    })();
    """##

    /// The builds of one player version, in the order they are tried.
    private static let variants = [
        "tv-player-ias.vflset/tv-player-ias.js",
        "player_es6.vflset/en_US/base.js",
        "player_ias.vflset/en_US/base.js",
    ]

    /// The builds to try: DEBUG `-UITestDefault youtube.playerVariant=<index>` pins one
    /// (2 is the main build, which `b485e332`'s solver can only run tolerantly).
    private static var usable: [Int] {
        #if DEBUG
        if let pinned = HypnosDefaults.store.object(forKey: "youtube.playerVariant") as? Int, variants.indices.contains(pinned) {
            return [pinned]
        }
        #endif
        return Array(variants.indices)
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    private var current: (player: Player, checked: Date)?
    /// The solver's parsed form of one build of `current`, which later solves start from.
    private var preprocessed: (key: String, code: String)?
    /// The build that solved last, tried first for the same player version.
    private var solvedBy: (id: String, variant: Int, tolerant: Bool)?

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
        for variant in Self.usable {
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
        for variant in ([first] + Self.usable.filter({ $0 != first })).filter(Self.usable.contains) {
            let source: String
            do {
                source = variant == player.variant ? player.source : try await script(id: player.id, variant: variant)
            } catch {
                if error is CancellationError { throw error }
                failure = error
                continue
            }
            // The build as the solver trims it, then, if that can't run, with
            // each statement under its own try/catch.
            // A build that needed tolerant mode last time starts there again.
            let startsTolerant = solvedBy.map { $0.id == player.id && $0.variant == variant && $0.tolerant } ?? false
            for tolerant in startsTolerant ? [true, false] : [false, true] {
                do {
                    let answers = try solve(requests, count: n.count + signatures.count, source: source,
                                            key: "\(player.id)-\(variant)\(tolerant ? "-tolerant" : "")", tolerant: tolerant)
                    solvedBy = (player.id, variant, tolerant)
                    return answers
                } catch {
                    if error is CancellationError { throw error }
                    AppLogger.youtube.error("Player build \(variant, privacy: .public) of \(player.id, privacy: .public) can't be solved (tolerant: \(tolerant, privacy: .public)): \(error.localizedDescription, privacy: .public)")
                    failure = error
                }
            }
        }
        throw failure
    }

    private func solve(_ requests: [[String: Any]], count: Int, source: String, key: String,
                       tolerant: Bool = false) throws -> (n: [String: String], signatures: [String: String]) {
        let start = Date()
        let context = JSContext()!
        var thrown: String?
        context.exceptionHandler = { _, exception in thrown = exception?.toString() }
        context.evaluateScript(YouTubeSolverScript.lib)
        context.evaluateScript("Object.assign(globalThis, lib);")
        context.evaluateScript(YouTubeSolverScript.core)
        if let thrown { throw YouTubePlayerScriptError.solverFailed("loading the solver: \(thrown)") }

        var input: [String: Any] = ["requests": requests]
        // Statements that fail to start are noted here, not thrown (tolerant mode).
        if tolerant { context.evaluateScript("globalThis.__swallowed = [];") }
        // The parsed player from an earlier launch, so a relaunch skips the parse.
        if preprocessed?.key != key, let code = loadPreprocessed(key: key) { preprocessed = (key, code) }
        if let preprocessed, preprocessed.key == key {
            input["type"] = "preprocessed"
            input["preprocessed_player"] = preprocessed.code
        } else {
            input["type"] = "player"
            input["player"] = source
            input["output_preprocessed"] = true
            if tolerant { context.evaluateScript(Self.tolerantShim) }
        }
        let output = context.objectForKeyedSubscript("jsc").call(withArguments: [input])
        if let thrown { throw YouTubePlayerScriptError.solverFailed(thrown) }
        guard let result = output?.toDictionary(), result["type"] as? String == "result",
              let responses = result["responses"] as? [[String: Any]] else {
            throw YouTubePlayerScriptError.solverFailed("no result")
        }
        if let code = result["preprocessed_player"] as? String {
            preprocessed = (key, code)
            storePreprocessed(code, key: key)
        }
        if tolerant {
            let swallowed = context.objectForKeyedSubscript("__swallowed")?.toArray()?.compactMap { $0 as? String } ?? []
            AppLogger.youtube.info("Solved with the player's start-up statements run one by one: \(swallowed.count, privacy: .public) failed to start (\(swallowed.first ?? "none", privacy: .public))")
        }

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

    /// The solver's parsed form of a player build, kept in Caches beside the script (the solver's
    /// version is in the name, so a new solver parses again). ~3 MB; the parse is what takes the time.
    private func preprocessedFile(key: String) -> URL {
        Self.cacheDirectory.appendingPathComponent("\(key)-ejs\(YouTubeSolverScript.version).pre")
    }

    private func loadPreprocessed(key: String) -> String? {
        try? String(contentsOf: preprocessedFile(key: key), encoding: .utf8)
    }

    private func storePreprocessed(_ code: String, key: String) {
        try? FileManager.default.createDirectory(at: Self.cacheDirectory, withIntermediateDirectories: true)
        try? code.write(to: preprocessedFile(key: key), atomically: true, encoding: .utf8)
    }

    /// Fetches the current player and parses it once, so the first video of a launch finds both done.
    /// Quick when the cache has them; ~2-4 s once per player version otherwise.
    func prewarm() async {
        guard (try? YouTubeConsent.require()) != nil, let player = try? await player(),
              warmed != player.id else { return }
        warmed = player.id
        _ = try? await solve(n: ["prewarm0123456789"], for: player)
    }

    private var warmed: String?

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
