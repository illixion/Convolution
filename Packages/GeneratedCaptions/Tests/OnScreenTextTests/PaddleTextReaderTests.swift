import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import Testing
@testable import OnScreenText

#if !os(tvOS)

/// The pieces that need no model: the dictionary parser, CTC decoding and the
/// connected-blob grouping.
struct PaddleTextReaderUnitTests {
    @Test func yamlScalars() {
        #expect(PaddleDictionary.scalar("'a'") == "a")
        #expect(PaddleDictionary.scalar("''''") == "'")
        #expect(PaddleDictionary.scalar("' '") == " ")
        #expect(PaddleDictionary.scalar("'é'") == "é")
        #expect(PaddleDictionary.scalar("\"\\u00e9\\n\"") == "é\n")
        #expect(PaddleDictionary.scalar("\"\\\"\"") == "\"")
        #expect(PaddleDictionary.scalar("plain") == "plain")
        #expect(PaddleDictionary.scalar("'unterminated") == nil)
    }

    @Test func dictionaryComesFromThePostProcessList() {
        let yaml = """
        Global:
          model_name: x
        PreProcess:
          character_dict:
          - 'wrong'
        PostProcess:
          name: CTCLabelDecode
          character_dict:
          - 'a'
          - ''''
          - ' '
        Other:
          key: 1
        """
        #expect(PaddleDictionary.parse(yaml: yaml) == ["a", "'", " "])
        #expect(PaddleDictionary.parse(yaml: "PostProcess:\n  name: x\n") == nil)
    }

    @Test func combiningMarksDoNotEatTheListPrefix() {
        // U+FF9E joins the space before it into one Character.
        let yaml = "PostProcess:\n  character_dict:\n  - \u{FF9D}\n  - \u{FF9E}\n  - \u{FF9F}\n  - 'a'\nNext:\n  x: 1\n"
        #expect(PaddleDictionary.parse(yaml: yaml)?.count == 4)
    }

    @Test func ctcMergesRepeatsAndDropsBlanks() {
        // classes: 0 blank, 1 "a", 2 "b"; steps: a a blank a b b
        let characters = ["", "a", "b"]
        func row(_ k: Int) -> [Float] { (0..<3).map { $0 == k ? 0.9 : 0.05 } }
        let scores = [1, 1, 0, 1, 2, 2].flatMap(row)
        let (text, confidence) = PaddleTextReader.decode(scores, steps: 6, classes: 3, characters: characters)
        #expect(text == "aab")
        #expect(abs(confidence - 0.9) < 0.001)
        #expect(PaddleTextReader.decode(row(0), steps: 1, classes: 3, characters: characters).0 == "")
    }

    @Test func blobsGroupTouchingPixelsOnly() {
        let width = 12, height = 6
        var map = [Float](repeating: 0, count: width * height)
        for x in 1...4 { map[2 * width + x] = 0.9 }          // a bar
        map[3 * width + 5] = 0.9                              // touches the bar's end diagonally
        map[5 * width + 10] = 0.9                             // alone
        let blobs = PaddleTextReader.blobs(probability: map, width: width, height: height)
        #expect(blobs.count == 2)
        let bar = blobs.first { $0.minX == 1 }
        #expect(bar?.maxX == 5 && bar?.minY == 2 && bar?.maxY == 3)
    }
}

/// The real networks on drawn subtitles. Off unless `ONSCREEN_OCR_MODELS`
/// names a folder holding `PP-OCRv5_mobile_det_onnx` and the recognizer
/// folders (each with `inference.onnx` and `inference.yml`), as downloaded
/// from huggingface.co/PaddlePaddle.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ONSCREEN_OCR_MODELS"] != nil), .serialized)
struct PaddleTextReaderModelTests {
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ONSCREEN_OCR_MODELS"] ?? "/nonexistent")

    static func reader(_ recognizer: String = "latin_PP-OCRv5_mobile_rec_onnx") throws -> PaddleTextReader {
        let yaml = try String(contentsOf: folder.appending(path: "\(recognizer)/inference.yml"), encoding: .utf8)
        let dictionary = try #require(PaddleDictionary.parse(yaml: yaml))
        return try PaddleTextReader(detectorURL: folder.appending(path: "PP-OCRv5_mobile_det_onnx/inference.onnx"),
                                    recognizerURL: folder.appending(path: "\(recognizer)/inference.onnx"),
                                    dictionary: dictionary, threads: 2)
    }

    @Test func dictionariesParseLikeYAML() throws {
        // Count and digest of the list a YAML library reads from each file.
        let expected: [String: (Int, String)] = [
            "en_PP-OCRv5_mobile_rec_onnx": (436, "10216713ba5f7a7d"),
            "latin_PP-OCRv5_mobile_rec_onnx": (836, "c3ab00106e4a4d15"),
            "PP-OCRv5_mobile_rec_onnx": (18383, "17665d27ed39f0de"),
        ]
        for (name, (count, digest)) in expected {
            let yaml = try String(contentsOf: Self.folder.appending(path: "\(name)/inference.yml"), encoding: .utf8)
            let characters = try #require(PaddleDictionary.parse(yaml: yaml))
            #expect(characters.count == count, "\(name)")
            let hash = SHA256.hash(data: Data(characters.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
            #expect(hash.hasPrefix(digest), "\(name)")
        }
    }

    @Test func readsDrawnSubtitles() throws {
        let reader = try Self.reader()
        let cases: [(lines: [String], size: CGFloat, bold: Bool, outlined: Bool)] = [
            (["THIS IS THE STRANGEST PLACE IN THE WHOLE GAME"], 64, true, true),
            (["Nobody ever expected the bridge to be here,", "yet every player walks right past it."], 54, true, true),
            (["You can find this secret by driving north"], 48, true, false),
            (["In 2007 a modder found 1,204 unused models,", "including 37 cars, and nobody noticed."], 52, false, true),
        ]
        for (index, test) in cases.enumerated() {
            let frame = Self.frame(lines: test.lines, size: test.size, bold: test.bold, outlined: test.outlined, seed: UInt64(index + 1))
            let lines = try frame.withImage { try reader.read($0) }
            let got = lines.map(\.text).joined(separator: " ").lowercased()
            let want = test.lines.joined(separator: " ").lowercased()
            #expect(Self.distance(got, want) <= max(1, want.count / 40), "case \(index): read \(got.debugDescription)")
            #expect(lines.count == test.lines.count, "case \(index): \(lines.count) lines")
            #expect(lines.allSatisfy { $0.confidence > 0.7 })
        }
    }

    @Test func findsNothingInAPictureWithoutText() throws {
        let reader = try Self.reader()
        let frame = Self.frame(lines: [], size: 50, bold: true, outlined: false, seed: 9)
        #expect(try frame.withImage { try reader.read($0) }.isEmpty)
    }

    @Test func aFrameTakesAFewTensOfMilliseconds() throws {
        let reader = try Self.reader()
        let frame = Self.frame(lines: ["Seriously, who designed this intersection?!"], size: 58, bold: true, outlined: true, seed: 3)
        _ = try frame.withImage { try reader.read($0) } // warm
        let started = Date.now
        for _ in 0..<10 { _ = try frame.withImage { try reader.read($0) } }
        let each = Date.now.timeIntervalSince(started) / 10
        print("PP-OCRv5 read a 1920x486 frame in \(Int(each * 1000)) ms")
        #expect(each < 0.5)
    }

    // MARK: Drawing

    struct Frame {
        var pixels: [UInt8]
        var width: Int, height: Int
        func withImage<T>(_ body: (PaddleImage) throws -> T) rethrows -> T {
            try pixels.withUnsafeBufferPointer { buffer in
                try body(PaddleImage(base: buffer.baseAddress!, width: width, height: height, rowBytes: width * 4))
            }
        }
    }

    /// 1920 x 486 (the lower 45% of a 1080p picture): a busy background and centred lines.
    static func frame(lines: [String], size: CGFloat, bold: Bool, outlined: Bool, seed: UInt64) -> Frame {
        let width = 1920, height = 486
        var generator = SplitMix(seed: seed)
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: space, bitmapInfo: info)!
            context.setFillColor(CGColor(red: 0.15, green: 0.25, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            for _ in 0..<60 {
                context.setFillColor(CGColor(red: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator),
                                             blue: .random(in: 0...1, using: &generator), alpha: 0.5))
                context.fillEllipse(in: CGRect(x: .random(in: 0...1800, using: &generator), y: .random(in: 0...400, using: &generator),
                                               width: .random(in: 40...300, using: &generator), height: .random(in: 30...200, using: &generator)))
            }
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            var baseline = CGFloat(height) * 0.5 + CGFloat(lines.count) * size * 0.6
            for line in lines {
                var attributes: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1),
                ]
                if outlined {
                    attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
                    attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -6 // negative: fill and stroke
                }
                let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
                let bounds = CTLineGetBoundsWithOptions(ctLine, [])
                context.textPosition = CGPoint(x: (CGFloat(width) - bounds.width) / 2, y: baseline)
                CTLineDraw(ctLine, context)
                baseline -= size * 1.2
            }
        }
        return Frame(pixels: pixels, width: width, height: height)
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var previous = Array(0...b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1]
            for (j, cb) in b.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (ca == cb ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
#endif
