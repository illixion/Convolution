/*
 Hypnos - DVD (VobSub) subtitles from a Matroska track

 S_VOBSUB blocks are DVD subpicture units: a size, a pointer to the control
 sequences, run-length coded pixels (two interlaced fields, 2 bits a pixel,
 four colours) and commands: when to show and hide it, the box, which
 palette entries the four colours are and how opaque each is. The palette
 is the track's CodecPrivate, the `.idx` text (`palette: 000000, ffffff, …`
 and `size: 720x480`). Each unit becomes an image cue like a PGS caption's.
 */

import CoreGraphics
import Foundation
import MatroskaRemux
import RAVEUI

enum VobSubDecoder {
    struct Header {
        var palette: [UInt32]   // 0xRRGGBB
        var width: Int
        var height: Int

        init(idx: [UInt8]) {
            let text = String(decoding: idx, as: UTF8.self)
            var palette: [UInt32] = []
            var width = 720, height = 480
            for line in text.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.lowercased().hasPrefix("palette:") {
                    palette = trimmed.dropFirst(8).split(separator: ",")
                        .compactMap { UInt32($0.trimmingCharacters(in: .whitespaces), radix: 16) }
                } else if trimmed.lowercased().hasPrefix("size:") {
                    let parts = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces).lowercased().split(separator: "x")
                    if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 { width = w; height = h }
                }
            }
            if palette.count < 16 {
                palette += (palette.count ..< 16).map { UInt32($0 * 17) * 0x010101 }
            }
            self.palette = palette
            self.width = width
            self.height = height
        }
    }

    struct Unit {
        var start: Double
        var end: Double?
        var x: Int, y: Int, width: Int, height: Int
        var colors: [UInt32]   // four RGBA (premultiplied) values
        var pixels: [UInt8]    // width * height, values 0...3
    }

    /// The units in `blocks` as image cues, in the blocks' own seconds.
    static func track(from blocks: [SubtitleBlock], header: Header, trackID: Int) -> RAVESubtitleTrack {
        var units: [Unit] = []
        for block in blocks {
            if let unit = decode(block, header: header) { units.append(unit) }
        }
        units.sort { $0.start < $1.start }
        var cues: [RAVESubtitleCue] = []
        for (index, unit) in units.enumerated() {
            let next = index + 1 < units.count ? units[index + 1].start : .infinity
            let end = min(unit.end ?? (unit.start + 10), next, unit.start + 30)
            guard end > unit.start else { continue }
            let frame = CGRect(x: Double(unit.x) / Double(header.width), y: Double(unit.y) / Double(header.height),
                               width: Double(unit.width) / Double(header.width),
                               height: Double(unit.height) / Double(header.height))
            let image = RAVESubtitleImage(id: trackID << 40 ^ Int(unit.start * 1000), frame: frame) { makeImage(unit) }
            cues.append(RAVESubtitleCue(start: unit.start, end: end, image: image))
        }
        return RAVESubtitleTrack(cues: cues)
    }

    static func decode(_ block: SubtitleBlock, header: Header) -> Unit? {
        let d = block.data
        guard d.count > 4 else { return nil }
        func u16(_ i: Int) -> Int { i + 1 < d.count ? Int(d[i]) << 8 | Int(d[i + 1]) : 0 }
        let control = u16(2)
        var cursor = control
        var palette = [0, 1, 2, 3], alpha = [0, 15, 15, 15]
        var x1 = 0, x2 = 0, y1 = 0, y2 = 0
        var field0 = 0, field1 = 0
        var startDelay: Double?
        var stopDelay: Double?
        var guardCount = 0
        while cursor + 4 <= d.count, guardCount < 64 {
            guardCount += 1
            let delay = Double(u16(cursor)) * 1024 / 90_000
            let next = u16(cursor + 2)
            var i = cursor + 4
            commands: while i < d.count {
                switch d[i] {
                case 0x00: i += 1
                case 0x01: startDelay = startDelay ?? delay; i += 1
                case 0x02: stopDelay = delay; i += 1
                case 0x03:
                    guard i + 2 < d.count else { break commands }
                    palette = [Int(d[i + 2] & 0xF), Int(d[i + 2] >> 4), Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4)]
                    i += 3
                case 0x04:
                    guard i + 2 < d.count else { break commands }
                    alpha = [Int(d[i + 2] & 0xF), Int(d[i + 2] >> 4), Int(d[i + 1] & 0xF), Int(d[i + 1] >> 4)]
                    i += 3
                case 0x05:
                    guard i + 6 < d.count else { break commands }
                    x1 = Int(d[i + 1]) << 4 | Int(d[i + 2] >> 4)
                    x2 = Int(d[i + 2] & 0xF) << 8 | Int(d[i + 3])
                    y1 = Int(d[i + 4]) << 4 | Int(d[i + 5] >> 4)
                    y2 = Int(d[i + 5] & 0xF) << 8 | Int(d[i + 6])
                    i += 7
                case 0x06:
                    guard i + 4 < d.count else { break commands }
                    field0 = u16(i + 1); field1 = u16(i + 3)
                    i += 5
                default: break commands // 0xFF ends the sequence
                }
            }
            if next == cursor || next >= d.count { break }
            cursor = next
        }
        let width = x2 - x1 + 1, height = y2 - y1 + 1
        guard width > 0, height > 0, width <= 2048, height <= 1200, field0 > 0, field1 > 0 else { return nil }
        let pixels = rle(d, width: width, height: height, fields: (field0, field1))
        let colors = (0 ..< 4).map { index -> UInt32 in
            let rgb = header.palette[palette[index] & 0xF]
            let a = UInt32(alpha[index] * 17)
            let r = (rgb >> 16 & 0xFF) * a / 255, g = (rgb >> 8 & 0xFF) * a / 255, b = (rgb & 0xFF) * a / 255
            return a << 24 | r << 16 | g << 8 | b
        }
        guard colors.contains(where: { $0 >> 24 != 0 }) else { return nil }
        let start = block.start + (startDelay ?? 0)
        let end = stopDelay.map { block.start + $0 } ?? block.duration.map { block.start + $0 }
        return Unit(start: start, end: end, x: x1, y: y1, width: width, height: height, colors: colors, pixels: pixels)
    }

    private static func rle(_ d: [UInt8], width: Int, height: Int, fields: (Int, Int)) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        for field in 0 ..< 2 {
            var offset = field == 0 ? fields.0 : fields.1
            var nibble = 0 // 0 = high half of d[offset], 1 = low
            func next() -> Int {
                guard offset < d.count else { return 0 }
                let value = nibble == 0 ? Int(d[offset] >> 4) : Int(d[offset] & 0xF)
                nibble += 1
                if nibble == 2 { nibble = 0; offset += 1 }
                return value
            }
            var row = field
            var x = 0
            while row < height, offset < d.count {
                var code = next()
                if code < 4 {
                    code = code << 4 | next()
                    if code < 0x10 {
                        code = code << 4 | next()
                        if code < 0x40 { code = code << 4 | next() }
                    }
                }
                var run = code >> 2
                let color = UInt8(code & 3)
                if run == 0 || x + run > width { run = width - x }
                for k in 0 ..< run { out[row * width + x + k] = color }
                x += run
                if x >= width {
                    x = 0
                    row += 2
                    if nibble == 1 { nibble = 0; offset += 1 } // lines start on a byte
                }
            }
        }
        return out
    }

    static func makeImage(_ unit: Unit) -> CGImage? {
        var rgba = [UInt32](repeating: 0, count: unit.width * unit.height)
        for (i, p) in unit.pixels.enumerated() {
            let c = unit.colors[Int(p)]
            // Premultiplied, byte order R G B A on little-endian.
            rgba[i] = (c >> 24) << 24 | (c & 0xFF) << 16 | (c >> 8 & 0xFF) << 8 | (c >> 16 & 0xFF)
        }
        let data = rgba.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: unit.width, height: unit.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: unit.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
