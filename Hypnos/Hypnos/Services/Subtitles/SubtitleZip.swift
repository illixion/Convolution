/*
 Hypnos - reads a subtitle out of a ZIP archive

 Subtitle sites ship their files zipped (SubDL's downloads are one SRT, or a
 whole season, in a .zip), and Foundation has no ZIP reader. This one reads
 the central directory and inflates stored and deflated entries with the
 Compression framework (`COMPRESSION_ZLIB` is raw deflate, which is what a
 ZIP entry holds). Nothing else about ZIP is supported: no encryption, no
 ZIP64, no multi-part archives. Foundation and Compression only, so it
 builds on every platform.
 */

import Compression
import Foundation

enum SubtitleZip {
    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var size: Int
        var localHeaderOffset: Int
    }

    /// True when `data` starts like a ZIP archive.
    static func isZip(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4B, 0x03, 0x04])
    }

    /// Text subtitle files in the archive, in archive order.
    static func subtitleEntries(in data: Data) -> [Entry] {
        entries(in: data).filter { entry in
            let name = entry.name.lowercased()
            return !name.hasSuffix("/") && !name.contains("__macosx") && (name.hasSuffix(".srt") || name.hasSuffix(".vtt"))
        }
    }

    /// The entry for an episode of a season pack (`S02E16`, `2x16`, `E16`),
    /// else the only or first subtitle. `nil` when the archive holds none.
    static func bestEntry(in data: Data, season: Int?, episode: Int?) -> Entry? {
        let all = subtitleEntries(in: data)
        guard let episode else { return all.first }
        let patterns = [
            String(format: "s0*%d[ ._-]?e0*%d(?![0-9])", season ?? 0, episode),
            String(format: "(?<![0-9])%d[x ]0*%d(?![0-9])", season ?? 0, episode),
            String(format: "(?<![a-z0-9])e(p(isode)?)?[ ._-]?0*%d(?![0-9])", episode),
            // "16 Tom Keen.en.srt": the episode number leads the file name.
            String(format: "^0*%d(?![0-9])", episode),
        ]
        for pattern in patterns {
            let matches = all.filter { entry in
                let file = (entry.name as NSString).lastPathComponent
                return file.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
            // A pack often holds a plain and an SDH copy: the plain one first.
            if let best = matches.first(where: { !isHearingImpaired($0.name) }) ?? matches.first { return best }
        }
        return all.count == 1 ? all.first : nil
    }

    private static func isHearingImpaired(_ name: String) -> Bool {
        name.range(of: "(^|[ ._-])(sdh|hi|cc)([ ._-]|$)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The bytes of one entry, or nil when it can't be read.
    static func contents(of entry: Entry, in data: Data) -> Data? {
        let offset = entry.localHeaderOffset
        guard offset >= 0, offset + 30 <= data.count, u32(data, offset) == 0x04034B50 else { return nil }
        let start = offset + 30 + Int(u16(data, offset + 26)) + Int(u16(data, offset + 28))
        guard start >= 0, start + entry.compressedSize <= data.count else { return nil }
        let body = data.subdata(in: start ..< start + entry.compressedSize)
        switch entry.method {
        case 0:
            return body
        case 8:
            guard entry.size > 0, entry.size < 32_000_000 else { return nil }
            var output = Data(count: entry.size)
            let written = output.withUnsafeMutableBytes { out in
                body.withUnsafeBytes { input in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, entry.size,
                                              input.bindMemory(to: UInt8.self).baseAddress!, body.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            return written == entry.size ? output : nil
        default:
            return nil
        }
    }

    // MARK: - Central directory

    static func entries(in data: Data) -> [Entry] {
        // The end record sits in the last 64 KB + 22 bytes.
        guard data.count >= 22 else { return [] }
        let lowest = max(0, data.count - 22 - 65_535)
        var end = data.count - 22
        while end >= lowest, u32(data, end) != 0x06054B50 { end -= 1 }
        guard end >= lowest else { return [] }
        let count = Int(u16(data, end + 10))
        var cursor = Int(u32(data, end + 16))
        var result: [Entry] = []
        for _ in 0 ..< count {
            guard cursor >= 0, cursor + 46 <= data.count, u32(data, cursor) == 0x02014B50 else { break }
            let nameLength = Int(u16(data, cursor + 28))
            let extraLength = Int(u16(data, cursor + 30))
            let commentLength = Int(u16(data, cursor + 32))
            guard cursor + 46 + nameLength <= data.count else { break }
            let nameData = data.subdata(in: cursor + 46 ..< cursor + 46 + nameLength)
            let flags = u16(data, cursor + 8)
            // Bit 11: UTF-8 names; otherwise CP437, close enough to Latin-1 for the ASCII names that matter.
            let name = String(data: nameData, encoding: flags & 0x800 != 0 ? .utf8 : .isoLatin1) ?? ""
            result.append(Entry(name: name, method: u16(data, cursor + 10),
                                compressedSize: Int(u32(data, cursor + 20)), size: Int(u32(data, cursor + 24)),
                                localHeaderOffset: Int(u32(data, cursor + 42))))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return result
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | UInt16(data[base + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base]) | UInt32(data[base + 1]) << 8 | UInt32(data[base + 2]) << 16 | UInt32(data[base + 3]) << 24
    }
}
