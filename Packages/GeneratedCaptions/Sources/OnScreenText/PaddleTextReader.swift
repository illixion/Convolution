/*
 On-screen text: PP-OCRv5 (PaddleOCR, Apache-2.0) on ONNX Runtime CPU.

 Reads the text in a BGRA picture in two passes, both plain CPU compute that
 this type runs on the caller's thread:

 1. **Detection** (`PP-OCRv5_mobile_det`): the picture, scaled so its long side
    is at most 960 px (and both sides a multiple of 32), gives a map of how
    likely each pixel is text. Pixels over 0.3 are grouped into connected
    blobs; a blob whose mean probability inside its box is under 0.6 is
    dropped, and the rest are grown by `area * 1.5 / perimeter` on each side
    (DBNet's "unclip", since the map is trained on shrunken text). Subtitles
    are horizontal, so the boxes are upright rectangles: Paddle's rotated
    polygons and its vertical-text handling are not needed.
 2. **Recognition** (`PP-OCRv5_mobile_rec`, one per script): each box is cut
    from the picture at full size, scaled to 48 px high, and read by CTC
    greedy decoding.

 This replaced Apple's Vision, whose text recognizer wedged inside
 `TextRecognition` on a Vision Pro (2026-11-29, a semaphore nothing signalled,
 with no timeout or cancel) and had to be waited on by threads of the app's
 cooperative pool until the app starved. An ONNX Runtime run cannot be left
 waiting on a system service.

 Measured against Vision on synthetic subtitle frames (2026-11-29, M-series
 Mac, 2 threads): 0 character errors in 609 against Vision's 1, 80-90 ms a
 frame against Vision's 60-90 ms, and no warm-up (Vision's first frame took
 45 s).
 */

#if !os(tvOS)
import Accelerate
import CoreGraphics
import Foundation

/// A BGRA picture the reader looks at without copying it.
struct PaddleImage {
    var base: UnsafePointer<UInt8>
    var width: Int
    var height: Int
    var rowBytes: Int
}

struct PaddleTextLine: Sendable, Equatable {
    var text: String
    /// Mean probability of the characters read, 0...1.
    var confidence: Float
    /// In pixels of the picture given to `read`, origin top-left.
    var box: CGRect
}

final class PaddleTextReader: @unchecked Sendable {
    enum ReaderError: LocalizedError {
        case dictionaryMismatch(expected: Int, got: Int)
        var errorDescription: String? {
            switch self {
            case .dictionaryMismatch(let expected, let got):
                return "The recognizer has \(got) classes but its dictionary gives \(expected)"
            }
        }
    }

    /// Detection works at most this many pixels on its long side.
    static let detectionLongSide = 960
    /// A pixel is text above this probability.
    static let pixelThreshold: Float = 0.3
    /// A box whose mean probability is lower is not text.
    static let boxThreshold: Float = 0.6
    static let unclipRatio: Double = 1.5
    /// The most boxes read in a picture (the largest first): a whole-picture
    /// region with a busy HUD must not cost a second a frame.
    static let maxLines = 12
    static let recognitionHeight = 48

    private let detector: OnnxFloatModel
    private let recognizer: OnnxFloatModel
    /// Index 0 is CTC's blank; the last is the space.
    private let characters: [String]
    private var checkedClasses = false

    /// `dictionary` is the recognizer's character list in file order.
    init(detectorURL: URL, recognizerURL: URL, dictionary: [String], threads: Int32 = 2) throws {
        detector = try OnnxFloatModel(modelURL: detectorURL, intraOpThreads: threads, name: "OnScreenTextDetector")
        recognizer = try OnnxFloatModel(modelURL: recognizerURL, intraOpThreads: threads, name: "OnScreenTextRecognizer")
        characters = [""] + dictionary + [" "]
    }

    /// The text lines in `image`, top to bottom, each left to right in a line.
    func read(_ image: PaddleImage) throws -> [PaddleTextLine] {
        let boxes = try detect(image)
        var lines: [PaddleTextLine] = []
        for box in boxes {
            let (text, confidence) = try recognize(image, box: box)
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(PaddleTextLine(text: trimmed, confidence: confidence, box: box)) }
        }
        // Reading order: rows of about a line's height, then left to right.
        return lines.sorted {
            let rowA = Int($0.box.midY / max(8, $0.box.height * 0.6)), rowB = Int($1.box.midY / max(8, $1.box.height * 0.6))
            return rowA != rowB ? $0.box.midY < $1.box.midY : $0.box.minX < $1.box.minX
        }
    }

    // MARK: Detection

    func detect(_ image: PaddleImage) throws -> [CGRect] {
        let longSide = max(image.width, image.height)
        let scale = min(1.0, Double(Self.detectionLongSide) / Double(longSide))
        let netWidth = max(32, Int((Double(image.width) * scale / 32).rounded()) * 32)
        let netHeight = max(32, Int((Double(image.height) * scale / 32).rounded()) * 32)

        let pixels = Self.scaled(image, x: 0, y: 0, width: image.width, height: image.height, toWidth: netWidth, toHeight: netHeight)
        let input = Self.tensor(pixels, width: netWidth, height: netHeight,
                                mean: (0.485, 0.456, 0.406), deviation: (0.229, 0.224, 0.225))
        let output = try detector.run(input, shape: [1, 3, Int64(netHeight), Int64(netWidth)])
        guard output.data.count >= netWidth * netHeight else { return [] }

        let blobs = Self.blobs(probability: output.data, width: netWidth, height: netHeight)
        var boxes: [CGRect] = []
        for blob in blobs {
            let width = blob.maxX - blob.minX + 1, height = blob.maxY - blob.minY + 1
            guard min(width, height) >= 3 else { continue }
            // The mean probability inside the box, not just inside the blob.
            var sum: Float = 0
            for y in blob.minY...blob.maxY {
                let row = y * netWidth
                for x in blob.minX...blob.maxX { sum += output.data[row + x] }
            }
            guard sum / Float(width * height) >= Self.boxThreshold else { continue }
            let distance = Double(width * height) * Self.unclipRatio / Double(2 * (width + height))
            let left = Double(blob.minX) - distance, right = Double(blob.maxX + 1) + distance
            let top = Double(blob.minY) - distance, bottom = Double(blob.maxY + 1) + distance
            guard min(right - left, bottom - top) >= 5 else { continue }
            let x0 = max(0, left / Double(netWidth) * Double(image.width))
            let x1 = min(Double(image.width), right / Double(netWidth) * Double(image.width))
            let y0 = max(0, top / Double(netHeight) * Double(image.height))
            let y1 = min(Double(image.height), bottom / Double(netHeight) * Double(image.height))
            guard x1 - x0 >= 4, y1 - y0 >= 4 else { continue }
            boxes.append(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        }
        boxes.sort { $0.width * $0.height > $1.width * $1.height }
        return Array(boxes.prefix(Self.maxLines))
    }

    struct Blob {
        var minX: Int, maxX: Int, minY: Int, maxY: Int
    }

    /// Connected groups (8-neighbour) of pixels over the threshold.
    static func blobs(probability: [Float], width: Int, height: Int) -> [Blob] {
        var state = [UInt8](repeating: 0, count: width * height) // 0 background, 1 text, 2 visited
        for i in 0..<(width * height) where probability[i] > pixelThreshold { state[i] = 1 }
        var blobs: [Blob] = []
        var stack: [Int32] = []
        for start in 0..<(width * height) where state[start] == 1 {
            state[start] = 2
            stack.append(Int32(start))
            var blob = Blob(minX: start % width, maxX: start % width, minY: start / width, maxY: start / width)
            while let index = stack.popLast() {
                let x = Int(index) % width, y = Int(index) / width
                blob.minX = min(blob.minX, x); blob.maxX = max(blob.maxX, x)
                blob.minY = min(blob.minY, y); blob.maxY = max(blob.maxY, y)
                for dy in -1...1 {
                    let ny = y + dy
                    guard ny >= 0, ny < height else { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        guard nx >= 0, nx < width else { continue }
                        let n = ny * width + nx
                        if state[n] == 1 { state[n] = 2; stack.append(Int32(n)) }
                    }
                }
            }
            blobs.append(blob)
        }
        return blobs
    }

    // MARK: Recognition

    func recognize(_ image: PaddleImage, box: CGRect) throws -> (String, Float) {
        let x = max(0, Int(box.minX.rounded(.down))), y = max(0, Int(box.minY.rounded(.down)))
        let width = min(image.width - x, Int(box.width.rounded(.up))), height = min(image.height - y, Int(box.height.rounded(.up)))
        guard width >= 2, height >= 2 else { return ("", 0) }
        let netHeight = Self.recognitionHeight
        let netWidth = min(1600, max(8, Int((Double(netHeight) * Double(width) / Double(height)).rounded(.up))))

        let pixels = Self.scaled(image, x: x, y: y, width: width, height: height, toWidth: netWidth, toHeight: netHeight)
        let input = Self.tensor(pixels, width: netWidth, height: netHeight, mean: (0.5, 0.5, 0.5), deviation: (0.5, 0.5, 0.5))
        let output = try recognizer.run(input, shape: [1, 3, Int64(netHeight), Int64(netWidth)])
        guard output.shape.count == 3 else { return ("", 0) }
        let steps = Int(output.shape[1]), classes = Int(output.shape[2])
        if !checkedClasses {
            guard classes == characters.count else { throw ReaderError.dictionaryMismatch(expected: characters.count, got: classes) }
            checkedClasses = true
        }
        guard steps > 0, output.data.count >= steps * classes else { return ("", 0) }
        return Self.decode(output.data, steps: steps, classes: classes, characters: characters)
    }

    /// CTC greedy decoding: the best class at each step, repeats merged, blanks dropped.
    static func decode(_ scores: [Float], steps: Int, classes: Int, characters: [String]) -> (String, Float) {
        var text = ""
        var confidence: Float = 0
        var count = 0
        var previous = 0
        for step in 0..<steps {
            let row = step * classes
            var best = 0
            var bestScore = scores[row]
            for c in 1..<classes where scores[row + c] > bestScore { best = c; bestScore = scores[row + c] }
            if best != 0, best != previous, best < characters.count {
                text += characters[best]
                confidence += bestScore
                count += 1
            }
            previous = best
        }
        return (text, count == 0 ? 0 : confidence / Float(count))
    }

    // MARK: Pixels

    /// The rectangle of `image` scaled to the given size, still BGRA.
    static func scaled(_ image: PaddleImage, x: Int, y: Int, width: Int, height: Int, toWidth: Int, toHeight: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: toWidth * toHeight * 4)
        var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: image.base + y * image.rowBytes + x * 4),
                                   height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: image.rowBytes)
        output.withUnsafeMutableBytes { bytes in
            var destination = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(toHeight),
                                            width: vImagePixelCount(toWidth), rowBytes: toWidth * 4)
            if toWidth == width, toHeight == height {
                vImageCopyBuffer(&source, &destination, 4, vImage_Flags(kvImageNoFlags))
            } else {
                vImageScale_ARGB8888(&source, &destination, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return output
    }

    /// Planar RGB floats, `(value / 255 - mean) / deviation` per channel.
    static func tensor(_ bgra: [UInt8], width: Int, height: Int,
                       mean: (Float, Float, Float), deviation: (Float, Float, Float)) -> [Float] {
        let plane = width * height
        var tensor = [Float](repeating: 0, count: plane * 3)
        let scaleR = 1 / (255 * deviation.0), scaleG = 1 / (255 * deviation.1), scaleB = 1 / (255 * deviation.2)
        let offsetR = -mean.0 / deviation.0, offsetG = -mean.1 / deviation.1, offsetB = -mean.2 / deviation.2
        bgra.withUnsafeBufferPointer { source in
            tensor.withUnsafeMutableBufferPointer { destination in
                for i in 0..<plane {
                    destination[i] = Float(source[i * 4 + 2]) * scaleR + offsetR
                    destination[plane + i] = Float(source[i * 4 + 1]) * scaleG + offsetG
                    destination[2 * plane + i] = Float(source[i * 4]) * scaleB + offsetB
                }
            }
        }
        return tensor
    }
}

/// The recognizer's character list, read from the `inference.yml` that ships
/// with each PaddleOCR model (`PostProcess.character_dict`).
enum PaddleDictionary {
    /// The characters in file order, or nil when the file has no list.
    static func parse(yaml: String) -> [String]? {
        var characters: [String] = []
        var inPostProcess = false, inList = false
        // Unicode scalars, not Characters: a half-width voiced mark (U+FF9E)
        // joins the space before it into one Character, and `hasPrefix("  - ")`
        // then fails on that entry.
        let marker = "  - ".unicodeScalars
        for rawLine in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if inList {
                guard line.unicodeScalars.starts(with: marker) || line == "  -" else { break }
                guard let value = scalar(String(String.UnicodeScalarView(line.unicodeScalars.dropFirst(4)))) else { return nil }
                characters.append(value)
            } else if line.hasPrefix("PostProcess:") {
                inPostProcess = true
            } else if inPostProcess, line.trimmingCharacters(in: .whitespaces) == "character_dict:" {
                inList = true
            } else if inPostProcess, !line.hasPrefix(" "), !line.isEmpty {
                inPostProcess = false
            }
        }
        return characters.isEmpty ? nil : characters
    }

    /// One YAML scalar: plain, 'single quoted' (`''` is a quote) or "double
    /// quoted" (with `\n \t \\ \" \xNN \uNNNN \UNNNNNNNN`).
    static func scalar(_ text: String) -> String? {
        let scalars = text.unicodeScalars
        guard let first = scalars.first else { return "" }
        if first == "'" {
            var result = String.UnicodeScalarView()
            var iterator = scalars.dropFirst().makeIterator()
            while let c = iterator.next() {
                if c == "'" {
                    // '' inside is one quote; a lone ' ends the string.
                    var peek = iterator
                    if peek.next() == "'" { result.append("'"); iterator = peek; continue }
                    return String(result)
                }
                result.append(c)
            }
            return nil
        }
        if first == "\"" {
            var result = String.UnicodeScalarView()
            var iterator = scalars.dropFirst().makeIterator()
            while let c = iterator.next() {
                if c == "\"" { return String(result) }
                guard c == "\\" else { result.append(c); continue }
                guard let e = iterator.next() else { return nil }
                switch e {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                case "0": result.append("\0")
                case "\\", "\"", "/", "'", " ": result.append(e)
                case "x", "u", "U":
                    let length = e == "x" ? 2 : (e == "u" ? 4 : 8)
                    var digits = ""
                    for _ in 0..<length { if let d = iterator.next() { digits.unicodeScalars.append(d) } }
                    guard let code = UInt32(digits, radix: 16), let scalar = Unicode.Scalar(code) else { return nil }
                    result.append(scalar)
                default: return nil
                }
            }
            return nil
        }
        return text
    }
}
#endif
