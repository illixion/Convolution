/*
 On-screen text: reading one frame.

 PP-OCRv5 on ONNX Runtime's CPU provider (`PaddleTextReader`), limited to the
 subtitle region. Apple's Vision did this until 2026-11-29, when its
 `TextRecognition` wedged on a Vision Pro with no way to time out or cancel
 the call: the threads waiting on it used up the app's cooperative pool, and
 closing the window froze the main thread until the watchdog killed the app.
 Vision also took 45 s to load its first model, and its accurate level could
 return nothing, silently, while that loaded. Nothing here can be left
 waiting on a system service.

 What the design keeps:
 - **Reads run on their own queue**, never on a cooperative thread, and one
   at a time. `readAsync` gives up after a timeout and reports it; the call
   it left behind finishes by itself, and until it does further frames are
   turned away (`busy`) instead of queued behind it.
 - **Most frames repeat the last one.** A subtitle stays several seconds; a
   coarse luminance map of the region (24 x 8 cells) that hasn't moved since
   the last frame read means the last reading still holds, at no cost. A
   fade changes the map, so a subtitle fading in is read again.
 */

import CoreGraphics
import CoreVideo
import Foundation

public final class OnScreenTextRecognizer: @unchecked Sendable {
    public struct Statistics: Sendable, Equatable {
        public var framesRead = 0
        public var framesReused = 0
        public var framesTimedOut = 0
        public var lastReadMilliseconds = 0.0
    }

    public enum ReadError: Error, Sendable, Equatable {
        /// The call did not return in time (it may still be running).
        case timedOut
        /// An earlier call has not returned yet.
        case busy
        /// The models are not on the device.
        case modelsMissing
    }

    private let lock = NSLock()
    private var lastMap: [UInt8] = []
    private var lastLines: [OnScreenTextLine] = []
    private var lastRegion: OnScreenTextRegion?
    private var stats = Statistics()
    private var inFlight = false
    private let script: OnScreenTextOCRModels.Script
    private let queue = DispatchQueue(label: "com.illixion.OnScreenText.ocr", qos: .utility)
    #if !os(tvOS)
    private var engine: PaddleTextReader?
    #endif

    /// `script`: the writing system of the text to read.
    public init(script: OnScreenTextOCRModels.Script = .latin) {
        self.script = script
    }

    public var statistics: Statistics { lock.withLock { stats } }

    /// Loads the models (a fraction of a second), off the calling thread.
    public func prepare(timeout: TimeInterval = 20) async throws {
        try await onQueue(timeout: timeout) { try self.loadEngine() }
    }

    /// Reads `frame`'s region on the recognizer's own queue. Throws `.timedOut`
    /// after `timeout` (the call goes on, and `.busy` follows until it ends),
    /// or `.busy` at once while an earlier call is out.
    func readAsync(_ frame: OnScreenPixelBuffer, region: OnScreenTextRegion, force: Bool,
                   timeout: TimeInterval = 5) async throws -> [OnScreenTextLine] {
        do {
            return try await onQueue(timeout: timeout) { try self.read(frame.buffer, region: region, force: force) }
        } catch ReadError.timedOut {
            lock.withLock { stats.framesTimedOut += 1 }
            throw ReadError.timedOut
        }
    }

    private func onQueue<T: Sendable>(timeout: TimeInterval, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let started = lock.withLock { () -> Bool in
                if inFlight { return false }
                inFlight = true
                return true
            }
            guard started else { continuation.resume(throwing: ReadError.busy); return }
            let once = Once()
            queue.async {
                let result = Result { try work() }
                self.lock.withLock { self.inFlight = false }
                if once.take() { continuation.resume(with: result) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if once.take() { continuation.resume(throwing: ReadError.timedOut) }
            }
        }
    }

    /// Forgets the last reading (a seek: the next frame is unrelated).
    public func reset() {
        lock.withLock { lastMap = []; lastLines = []; lastRegion = nil }
    }

    #if os(tvOS)
    private func loadEngine() throws {}

    /// The text lines in `region` of a 32BGRA frame (none on tvOS, which has no reader).
    public func read(_ buffer: CVPixelBuffer, region: OnScreenTextRegion, force: Bool = false) throws -> [OnScreenTextLine] { [] }
    #else
    private func loadEngine() throws {
        if lock.withLock({ engine != nil }) { return }
        guard OnScreenTextOCRModels.isInstalled(script) else { throw ReadError.modelsMissing }
        let files = OnScreenTextOCRModels.files(for: script)
        let yaml = try String(contentsOf: files.dictionary, encoding: .utf8)
        guard let dictionary = PaddleDictionary.parse(yaml: yaml) else { throw ReadError.modelsMissing }
        // Two threads: enough for 5 frames a second, and the narrator's voice
        // (ONNX Runtime too) and the playing video keep the rest of the cores.
        let loaded = try PaddleTextReader(detectorURL: files.detector, recognizerURL: files.recognizer,
                                          dictionary: dictionary, threads: 2)
        lock.withLock { engine = loaded }
    }

    /// The text lines in `region` of a 32BGRA frame. `force` reads it even
    /// when it looks like the last one (the map samples points, so a small
    /// change can slip past it; the caller forces a read now and then).
    /// Synchronous: call it on one thread at a time (`readAsync` does).
    public func read(_ buffer: CVPixelBuffer, region: OnScreenTextRegion, force: Bool = false) throws -> [OnScreenTextLine] {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return [] }
        let map = Self.luminanceMap(buffer, region: region)
        let reuse: [OnScreenTextLine]? = lock.withLock {
            guard !force, lastRegion == region, !map.isEmpty, map.count == lastMap.count else { return nil }
            var total = 0
            for i in map.indices { total += abs(Int(map[i]) - Int(lastMap[i])) }
            // Under 1.5 grey levels a cell on average: the same picture,
            // give or take compression noise.
            return Double(total) / Double(map.count) < 1.5 ? lastLines : nil
        }
        if let reuse {
            lock.withLock { stats.framesReused += 1 }
            return reuse
        }

        try loadEngine()
        guard let engine = lock.withLock({ self.engine }) else { throw ReadError.modelsMissing }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let left = min(width - 1, Int(region.left * Double(width))), top = min(height - 1, Int(region.top * Double(height)))
        let regionWidth = max(8, min(width - left, Int((region.right - region.left) * Double(width))))
        let regionHeight = max(8, min(height - top, Int((region.bottom - region.top) * Double(height))))

        let started = Date()
        let image = PaddleImage(base: base.assumingMemoryBound(to: UInt8.self).advanced(by: top * stride + left * 4),
                                width: regionWidth, height: regionHeight, rowBytes: stride)
        let found = try engine.read(image)
        let roi = region.rect
        let lines = found.map { line -> OnScreenTextLine in
            // Pixels of the region to fractions of the whole picture.
            let box = CGRect(x: roi.minX + line.box.minX / Double(regionWidth) * roi.width,
                             y: roi.minY + line.box.minY / Double(regionHeight) * roi.height,
                             width: line.box.width / Double(regionWidth) * roi.width,
                             height: line.box.height / Double(regionHeight) * roi.height)
            let color = Self.fillColor(base, width: width, height: height, stride: stride, box: box)
            return OnScreenTextLine(text: line.text, confidence: line.confidence, box: box,
                                    red: color.0, green: color.1, blue: color.2)
        }
        lock.withLock {
            lastMap = map; lastLines = lines; lastRegion = region
            stats.framesRead += 1
            stats.lastReadMilliseconds = Date().timeIntervalSince(started) * 1000
        }
        return lines
    }

    /// Mean of the brightest eighth of the pixels in `box` (a locked BGRA
    /// buffer), sampled on a grid of at most ~2000 points.
    private static func fillColor(_ base: UnsafeMutableRawPointer, width: Int, height: Int, stride: Int,
                                  box: CGRect) -> (Double, Double, Double) {
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let x0 = max(0, Int(box.minX * Double(width))), x1 = min(width, Int(box.maxX * Double(width)))
        let y0 = max(0, Int(box.minY * Double(height))), y1 = min(height, Int(box.maxY * Double(height)))
        guard x1 > x0, y1 > y0 else { return (0, 0, 0) }
        let step = max(1, Int(sqrt(Double((x1 - x0) * (y1 - y0)) / 2000)))
        var samples: [(luma: Int, r: Int, g: Int, b: Int)] = []
        samples.reserveCapacity(2200)
        var y = y0
        while y < y1 {
            var x = x0
            while x < x1 {
                let o = y * stride + x * 4
                let b = Int(pixels[o]), g = Int(pixels[o + 1]), r = Int(pixels[o + 2])
                samples.append(((77 * r + 150 * g + 29 * b) >> 8, r, g, b))
                x += step
            }
            y += step
        }
        samples.sort { $0.luma > $1.luma }
        let top = samples.prefix(max(1, samples.count / 8))
        let n = Double(top.count) * 255
        return (Double(top.reduce(0) { $0 + $1.r }) / n,
                Double(top.reduce(0) { $0 + $1.g }) / n,
                Double(top.reduce(0) { $0 + $1.b }) / n)
    }
    #endif

    /// 24 x 8 mean-luminance cells over the region.
    static func luminanceMap(_ buffer: CVPixelBuffer, region: OnScreenTextRegion) -> [UInt8] {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let columns = 24, rows = 8
        let left = Int(region.left * Double(width)), top = Int(region.top * Double(height))
        let regionWidth = max(columns, Int((region.right - region.left) * Double(width)))
        let regionHeight = max(rows, Int((region.bottom - region.top) * Double(height)))
        var map = [UInt8](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var sum = 0
                // 4 x 4 samples a cell: small text changes still move it.
                for sy in 0..<4 {
                    for sx in 0..<4 {
                        let x = min(width - 1, left + (column * 4 + sx) * regionWidth / (columns * 4))
                        let y = min(height - 1, top + (row * 4 + sy) * regionHeight / (rows * 4))
                        let o = y * stride + x * 4
                        sum += (29 * Int(pixels[o]) + 150 * Int(pixels[o + 1]) + 77 * Int(pixels[o + 2])) >> 8
                    }
                }
                map[row * columns + column] = UInt8(sum / 16)
            }
        }
        return map
    }
}

/// Takes a one-shot decision once: the first caller gets true.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func take() -> Bool { lock.withLock { defer { taken = true }; return !taken } }
}
