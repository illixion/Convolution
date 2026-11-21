/*
 Hypnos - a video's description as readable text (sideload builds only:
 `HYPNOS_YOUTUBE`)

 YouTube's description is plain text with the uploader's line breaks, and
 two things make it useful to read on the site that plain text loses:

 - **links** (`https://…`), which open in the system browser, and
 - **timestamps** ("1:23", "01:02:03"), which jump the video to that time:
   the chapter lists uploaders write there. A timestamp is a link with the
   private scheme `hypnos-seek://<seconds>`, which the details view's
   `openURL` hands to the player instead of the system.

 Hashtags and @mentions stay as text.
 */

#if HYPNOS_YOUTUBE

import Foundation

enum YouTubeDescription {
    static let seekScheme = "hypnos-seek"

    /// `text` with its links and timestamps made tappable.
    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let whole = NSRange(text.startIndex..., in: text)

        func range(_ ns: NSRange) -> Range<AttributedString.Index>? {
            guard let swift = Range(ns, in: text) else { return nil }
            let start = text.distance(from: text.startIndex, to: swift.lowerBound)
            let end = text.distance(from: text.startIndex, to: swift.upperBound)
            let lower = result.index(result.startIndex, offsetByCharacters: start)
            let upper = result.index(result.startIndex, offsetByCharacters: end)
            return lower..<upper
        }

        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var linked: [NSRange] = []
        detector?.enumerateMatches(in: text, options: [], range: whole) { match, _, _ in
            guard let match, let url = match.url, let target = range(match.range),
                  url.scheme == "http" || url.scheme == "https" else { return }
            result[target].link = url
            linked.append(match.range)
        }

        // `1:23`, `12:34`, `1:02:03` that isn't part of a longer run of digits and colons,
        // and isn't inside a link.
        if let stamps = try? NSRegularExpression(pattern: #"(?<![\d:])(?:\d{1,2}:)?\d{1,2}:\d{2}(?![\d:])"#) {
            for match in stamps.matches(in: text, range: whole) {
                guard !linked.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                      let swift = Range(match.range, in: text), let seconds = seconds(from: String(text[swift])),
                      let target = range(match.range), let url = URL(string: "\(seekScheme)://\(Int(seconds))") else { continue }
                result[target].link = url
            }
        }
        return result
    }

    /// "1:02:03" → 3723; nil unless minutes and seconds are in range.
    static func seconds(from stamp: String) -> Double? {
        let parts = stamp.split(separator: ":").compactMap { Int($0) }
        guard parts.count == stamp.split(separator: ":").count, (2...3).contains(parts.count) else { return nil }
        if parts.count == 3, parts[1] > 59 { return nil }
        guard parts.last! <= 59 else { return nil }
        return Double(parts.reduce(0) { $0 * 60 + $1 })
    }

    /// The seconds a `hypnos-seek://` link names.
    static func seekSeconds(_ url: URL) -> Double? {
        guard url.scheme == seekScheme, let host = url.host, let seconds = Double(host) else { return nil }
        return seconds
    }
}

#endif
