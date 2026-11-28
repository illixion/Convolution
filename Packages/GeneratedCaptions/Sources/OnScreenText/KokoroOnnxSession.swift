/*
 On-screen text: Kokoro-82M ONNX Runtime CPU session.

 Runs Kokoro-82M (`onnx-community/Kokoro-82M-v1.0-ONNX`, `model_quantized.onnx`)
 strictly on ONNX Runtime's CPU execution provider — never Core ML, never
 Espresso, never libBNNS — avoiding the uncatchable libBNNS SIGTRAP on
 iOS/visionOS 27 (FluidAudio #889).

 Excluded on tvOS where AI Narration is not offered and no tvOS ONNX Runtime
 binary slice is shipped.
 */

#if !os(tvOS)
import Foundation
import onnxruntime

final class KokoroOnnxSession: @unchecked Sendable {
    enum SessionError: LocalizedError {
        case apiUnavailable
        case ortError(String)
        case invalidInput(String)
        case invalidOutput(String)

        var errorDescription: String? {
            switch self {
            case .apiUnavailable: return "ONNX Runtime C API unavailable"
            case .ortError(let msg): return "ONNX Runtime error: \(msg)"
            case .invalidInput(let msg): return "Kokoro ONNX invalid input: \(msg)"
            case .invalidOutput(let msg): return "Kokoro ONNX invalid output: \(msg)"
            }
        }
    }

    private let api: UnsafePointer<OrtApi>
    private let env: OpaquePointer
    private let session: OpaquePointer
    private let memoryInfo: OpaquePointer
    private let inputNames: [String]
    private let outputName: String

    init(modelURL: URL, intraOpThreads: Int32 = 4) throws {
        guard let apiBase = OrtGetApiBase(),
              let api = apiBase.pointee.GetApi(UInt32(ORT_API_VERSION))
        else { throw SessionError.apiUnavailable }

        var envPtr: OpaquePointer?
        try Self.check(api, api.pointee.CreateEnv(ORT_LOGGING_LEVEL_WARNING, "OnScreenTextKokoro", &envPtr))
        guard let envPtr else { throw SessionError.ortError("CreateEnv returned nil") }

        var optionsPtr: OpaquePointer?
        do {
            try Self.check(api, api.pointee.CreateSessionOptions(&optionsPtr))
            guard let optionsPtr else { throw SessionError.ortError("CreateSessionOptions returned nil") }
            defer { api.pointee.ReleaseSessionOptions(optionsPtr) }

            // Strictly CPU execution provider (default when no EP is appended):
            // zero Core ML / Espresso / libBNNS involvement.
            try Self.check(api, api.pointee.SetIntraOpNumThreads(optionsPtr, intraOpThreads))
            try Self.check(api, api.pointee.SetInterOpNumThreads(optionsPtr, 1))
            try Self.check(api, api.pointee.SetSessionExecutionMode(optionsPtr, ORT_SEQUENTIAL))
            try Self.check(api, api.pointee.SetSessionGraphOptimizationLevel(optionsPtr, ORT_ENABLE_ALL))

            var sessionPtr: OpaquePointer?
            try modelURL.path.withCString { cPath in
                try Self.check(api, api.pointee.CreateSession(envPtr, cPath, optionsPtr, &sessionPtr))
            }
            guard let sessionPtr else { throw SessionError.ortError("CreateSession returned nil") }

            var memPtr: OpaquePointer?
            do {
                try Self.check(api, api.pointee.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memPtr))
                guard let memPtr else { throw SessionError.ortError("CreateCpuMemoryInfo returned nil") }

                var allocatorPtr: UnsafeMutablePointer<OrtAllocator>?
                try Self.check(api, api.pointee.GetAllocatorWithDefaultOptions(&allocatorPtr))
                guard let allocatorPtr else { throw SessionError.ortError("GetAllocatorWithDefaultOptions returned nil") }

                var inputCount: Int = 0
                try Self.check(api, api.pointee.SessionGetInputCount(sessionPtr, &inputCount))
                var inNames: [String] = []
                inNames.reserveCapacity(inputCount)
                for i in 0..<inputCount {
                    var namePtr: UnsafeMutablePointer<CChar>?
                    try Self.check(api, api.pointee.SessionGetInputName(sessionPtr, i, allocatorPtr, &namePtr))
                    if let namePtr {
                        inNames.append(String(cString: namePtr))
                        _ = api.pointee.AllocatorFree(allocatorPtr, namePtr)
                    }
                }

                var outNamePtr: UnsafeMutablePointer<CChar>?
                try Self.check(api, api.pointee.SessionGetOutputName(sessionPtr, 0, allocatorPtr, &outNamePtr))
                guard let outNamePtr else { throw SessionError.invalidOutput("missing output name") }
                let outName = String(cString: outNamePtr)
                _ = api.pointee.AllocatorFree(allocatorPtr, outNamePtr)

                self.api = api
                self.env = envPtr
                self.session = sessionPtr
                self.memoryInfo = memPtr
                self.inputNames = inNames
                self.outputName = outName
            } catch {
                if let memPtr { api.pointee.ReleaseMemoryInfo(memPtr) }
                api.pointee.ReleaseSession(sessionPtr)
                throw error
            }
        } catch {
            api.pointee.ReleaseEnv(envPtr)
            throw error
        }
    }

    deinit {
        api.pointee.ReleaseMemoryInfo(memoryInfo)
        api.pointee.ReleaseSession(session)
        api.pointee.ReleaseEnv(env)
    }

    /// Runs one Kokoro-82M inference pass on CPU.
    /// - Parameters:
    ///   - inputIDs: `[0, ...phonemeIDs, 0]` (length ≤ 512).
    ///   - style: 256-element style vector for the voice and phoneme length.
    ///   - speed: Speaking rate multiplier (e.g. 0.5...1.5).
    /// - Returns: 24 kHz mono Float32 PCM samples.
    func run(inputIDs: [Int64], style: [Float], speed: Float) throws -> [Float] {
        guard !inputIDs.isEmpty, inputIDs.count <= 512 else {
            throw SessionError.invalidInput("input_ids length \(inputIDs.count) out of range 1...512")
        }
        guard style.count == 256 else {
            throw SessionError.invalidInput("style length \(style.count), expected 256")
        }

        var idsCopy = inputIDs
        var styleCopy = style
        var speedCopy: [Float] = [speed]

        let idsShape: [Int64] = [1, Int64(idsCopy.count)]
        let styleShape: [Int64] = [1, 256]
        let speedShape: [Int64] = [1]

        let tokensName = inputNames.first { $0 == "input_ids" || $0 == "tokens" } ?? "input_ids"
        let styleName = inputNames.first { $0 == "style" } ?? "style"
        let speedName = inputNames.first { $0 == "speed" } ?? "speed"

        return try idsCopy.withUnsafeMutableBufferPointer { idsBuf in
            try styleCopy.withUnsafeMutableBufferPointer { styleBuf in
                try speedCopy.withUnsafeMutableBufferPointer { speedBuf in
                    var idsValue: OpaquePointer?
                    try Self.check(api, api.pointee.CreateTensorWithDataAsOrtValue(
                        memoryInfo,
                        idsBuf.baseAddress,
                        idsBuf.count * MemoryLayout<Int64>.stride,
                        idsShape,
                        idsShape.count,
                        ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64,
                        &idsValue
                    ))
                    defer { if let idsValue { api.pointee.ReleaseValue(idsValue) } }

                    var styleValue: OpaquePointer?
                    try Self.check(api, api.pointee.CreateTensorWithDataAsOrtValue(
                        memoryInfo,
                        styleBuf.baseAddress,
                        styleBuf.count * MemoryLayout<Float>.stride,
                        styleShape,
                        styleShape.count,
                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                        &styleValue
                    ))
                    defer { if let styleValue { api.pointee.ReleaseValue(styleValue) } }

                    var speedValue: OpaquePointer?
                    try Self.check(api, api.pointee.CreateTensorWithDataAsOrtValue(
                        memoryInfo,
                        speedBuf.baseAddress,
                        speedBuf.count * MemoryLayout<Float>.stride,
                        speedShape,
                        speedShape.count,
                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                        &speedValue
                    ))
                    defer { if let speedValue { api.pointee.ReleaseValue(speedValue) } }

                    let inputs: [OpaquePointer?] = [idsValue, styleValue, speedValue]
                    var outputs: [OpaquePointer?] = [nil]
                    defer { if let out = outputs[0] { api.pointee.ReleaseValue(out) } }

                    try tokensName.withCString { cTokens in
                        try styleName.withCString { cStyle in
                            try speedName.withCString { cSpeed in
                                try outputName.withCString { cOutput in
                                    let cInputNames: [UnsafePointer<CChar>?] = [cTokens, cStyle, cSpeed]
                                    let cOutputNames: [UnsafePointer<CChar>?] = [cOutput]
                                    try Self.check(api, api.pointee.Run(
                                        session,
                                        nil,
                                        cInputNames,
                                        inputs,
                                        inputs.count,
                                        cOutputNames,
                                        cOutputNames.count,
                                        &outputs
                                    ))
                                }
                            }
                        }
                    }

                    guard let outValue = outputs[0] else {
                        throw SessionError.invalidOutput("Run produced nil output")
                    }

                    var typeInfo: OpaquePointer?
                    try Self.check(api, api.pointee.GetTensorTypeAndShape(outValue, &typeInfo))
                    guard let typeInfo else {
                        throw SessionError.invalidOutput("GetTensorTypeAndShape returned nil")
                    }
                    defer { api.pointee.ReleaseTensorTypeAndShapeInfo(typeInfo) }

                    var elementCount: Int = 0
                    try Self.check(api, api.pointee.GetTensorShapeElementCount(typeInfo, &elementCount))
                    guard elementCount > 0 else { return [] }

                    var dataPtr: UnsafeMutableRawPointer?
                    try Self.check(api, api.pointee.GetTensorMutableData(outValue, &dataPtr))
                    guard let dataPtr else {
                        throw SessionError.invalidOutput("GetTensorMutableData returned nil")
                    }

                    let floatPtr = dataPtr.assumingMemoryBound(to: Float.self)
                    return Array(UnsafeBufferPointer(start: floatPtr, count: elementCount))
                }
            }
        }
    }

    private static func check(_ api: UnsafePointer<OrtApi>, _ status: OpaquePointer?) throws {
        guard let status else { return }
        defer { api.pointee.ReleaseStatus(status) }
        let msg = api.pointee.GetErrorMessage(status).map { String(cString: $0) } ?? "unknown error"
        throw SessionError.ortError(msg)
    }
}
#endif
