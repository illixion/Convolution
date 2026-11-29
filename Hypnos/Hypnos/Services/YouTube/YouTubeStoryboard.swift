/*
 Hypnos - YouTube scrub-preview frames (sideload builds only: `HYPNOS_YOUTUBE`)

 The player answer's `storyboards` spec is what yt-dlp turns into its `sb0…sb3`
 mhtml formats: a base URL, then one level per `|`, each
 `width#height#frames#columns#rows#interval ms#name#sigh`. A level's sprite
 sheet `n` is `base` with `$L` the level, `$N` its name, `$M` the sheet, and
 `&sigh=` appended. A sheet is `columns × rows` frames, one every `interval`.
 `RAVEScrubPreviewLoader` fetches and crops them as the scrubber is dragged.
 */

#if HYPNOS_YOUTUBE

import Foundation
import RAVEUI

enum YouTubeStoryboard {
    struct Level: Equatable {
        var index: Int
        var width: Int, height: Int
        var frames: Int
        var columns: Int, rows: Int
        var intervalMs: Int
        var name: String
        var sigh: String
    }

    static func levels(in spec: String) -> (base: String, levels: [Level])? {
        let parts = spec.components(separatedBy: "|")
        guard parts.count > 1 else { return nil }
        let levels = parts.dropFirst().enumerated().compactMap { index, text -> Level? in
            let f = text.components(separatedBy: "#")
            guard f.count >= 8, let w = Int(f[0]), let h = Int(f[1]), let n = Int(f[2]),
                  let c = Int(f[3]), let r = Int(f[4]), let i = Int(f[5]), w > 0, h > 0, n > 0, c > 0, r > 0
            else { return nil }
            return Level(index: index, width: w, height: h, frames: n, columns: c, rows: r,
                         intervalMs: i, name: f[6], sigh: f[7])
        }
        return levels.isEmpty ? nil : (parts[0], levels)
    }

    /// The sprites at the largest level up to 200 pixels wide (a 160-wide
    /// level is ~100 frames per sheet), else the smallest. `length` fills in
    /// the interval of a level that doesn't give one.
    static func sprites(spec: String, length: Double?) -> RAVEScrubSprites? {
        guard let (base, levels) = levels(in: spec) else { return nil }
        let usable = levels.filter { $0.intervalMs > 0 || length != nil }
        guard let level = usable.filter({ $0.width <= 200 }).max(by: { $0.width < $1.width })
                ?? usable.min(by: { $0.width < $1.width }) else { return nil }
        let interval = level.intervalMs > 0 ? Double(level.intervalMs) / 1000 : (length ?? 0) / Double(level.frames)
        guard interval > 0 else { return nil }
        let template = base.replacingOccurrences(of: "$L", with: String(level.index))
            .replacingOccurrences(of: "$N", with: level.name)
        let sigh = level.sigh.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? level.sigh
        return RAVEScrubSprites(
            tileWidth: level.width, tileHeight: level.height, columns: level.columns, rows: level.rows,
            frameCount: level.frames, interval: interval
        ) { sheet in
            URL(string: template.replacingOccurrences(of: "$M", with: String(sheet)) + "&sigh=" + sigh)
                ?? URL(string: "https://i.ytimg.com/")!
        }
    }

    /// The sprites for a video: from what the resolver already asked, else
    /// one more player call (the iOS client's answer lists them too).
    @MainActor
    static func sprites(for id: YouTubeVideoID) async -> RAVEScrubSprites? {
        var info = YouTubeVideoFacts.shared.info(for: id)
        if info?.storyboardSpec == nil {
            if let fetched = try? await YouTubeInnertube.shared.player(id) {
                YouTubeVideoFacts.shared.note(fetched)
                info = fetched
            }
        }
        if info?.storyboardSpec == nil, let ios = try? await YouTubeInnertube.shared.adaptiveStreams(id).info {
            info = ios
        }
        guard let info, !info.isLive, let spec = info.storyboardSpec else { return nil }
        return sprites(spec: spec, length: info.lengthSeconds)
    }
}

#endif
