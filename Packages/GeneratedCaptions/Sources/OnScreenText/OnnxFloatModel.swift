/*
 On-screen text: a Float32-in, Float32-out ONNX Runtime CPU model.

 What the text reader's two networks (detection, recognition) run on: strictly
 ONNX Runtime's CPU execution provider, so no Core ML, ANE, Espresso or libBNNS
 and nothing the system can leave a thread waiting on. A run is plain compute
 on the caller's thread; the owner decides which thread that is.

 Excluded on tvOS, which has no ONNX Runtime slice and no AI Narration.
 */

#if !os(tvOS)
import Foundation
import onnxruntime

final class OnnxFloatModel: @unchecked Sendable {
    struct Output {
        var shape: [Int64]
        var data: [Float]
    }

    enum ModelError: LocalizedError {
        case apiUnavailable
        case ortError(String)
        case invalidInput(String)
        case invalidOutput(String)

        var errorDescription: String? {
            switch self {
            case .apiUnavailable: return "ONNX Runtime C API unavailable"
            case .ortError(let message): return "ONNX Runtime error: \(message)"
            case .invalidInput(let message): return "ONNX model invalid input: \(message)"
            case .invalidOutput(let message): return "ONNX model invalid output: \(message)"
            }
        }
    }

    private let api: UnsafePointer<OrtApi>
    private let env: OpaquePointer
    private let session: OpaquePointer
    private let memoryInfo: OpaquePointer
    private let inputName: String
    private let outputName: String

    /// Opens `modelURL` for a single float input and a single float output.
    init(modelURL: URL, intraOpThreads: Int32, name: String) throws {
        guard let apiBase = OrtGetApiBase(),
              let api = apiBase.pointee.GetApi(UInt32(ORT_API_VERSION))
        else { throw ModelError.apiUnavailable }

        var envPtr: OpaquePointer?
        try Self.check(api, api.pointee.CreateEnv(ORT_LOGGING_LEVEL_ERROR, name, &envPtr))
        guard let envPtr else { throw ModelError.ortError("CreateEnv returned nil") }

        var optionsPtr: OpaquePointer?
        do {
            try Self.check(api, api.pointee.CreateSessionOptions(&optionsPtr))
            guard let optionsPtr else { throw ModelError.ortError("CreateSessionOptions returned nil") }
            defer { api.pointee.ReleaseSessionOptions(optionsPtr) }

            // No execution provider is appended: the CPU one is the default.
            try Self.check(api, api.pointee.SetIntraOpNumThreads(optionsPtr, intraOpThreads))
            try Self.check(api, api.pointee.SetInterOpNumThreads(optionsPtr, 1))
            try Self.check(api, api.pointee.SetSessionExecutionMode(optionsPtr, ORT_SEQUENTIAL))
            try Self.check(api, api.pointee.SetSessionGraphOptimizationLevel(optionsPtr, ORT_ENABLE_ALL))

            var sessionPtr: OpaquePointer?
            try modelURL.path.withCString { path in
                try Self.check(api, api.pointee.CreateSession(envPtr, path, optionsPtr, &sessionPtr))
            }
            guard let sessionPtr else { throw ModelError.ortError("CreateSession returned nil") }

            var memoryPtr: OpaquePointer?
            do {
                try Self.check(api, api.pointee.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memoryPtr))
                guard let memoryPtr else { throw ModelError.ortError("CreateCpuMemoryInfo returned nil") }

                var allocatorPtr: UnsafeMutablePointer<OrtAllocator>?
                try Self.check(api, api.pointee.GetAllocatorWithDefaultOptions(&allocatorPtr))
                guard let allocatorPtr else { throw ModelError.ortError("GetAllocatorWithDefaultOptions returned nil") }

                var inputPtr: UnsafeMutablePointer<CChar>?
                try Self.check(api, api.pointee.SessionGetInputName(sessionPtr, 0, allocatorPtr, &inputPtr))
                guard let inputPtr else { throw ModelError.invalidInput("missing input name") }
                let input = String(cString: inputPtr)
                _ = api.pointee.AllocatorFree(allocatorPtr, inputPtr)

                var outputPtr: UnsafeMutablePointer<CChar>?
                try Self.check(api, api.pointee.SessionGetOutputName(sessionPtr, 0, allocatorPtr, &outputPtr))
                guard let outputPtr else { throw ModelError.invalidOutput("missing output name") }
                let output = String(cString: outputPtr)
                _ = api.pointee.AllocatorFree(allocatorPtr, outputPtr)

                self.api = api
                self.env = envPtr
                self.session = sessionPtr
                self.memoryInfo = memoryPtr
                self.inputName = input
                self.outputName = output
            } catch {
                if let memoryPtr { api.pointee.ReleaseMemoryInfo(memoryPtr) }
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

    /// One forward pass over `input` (row-major, `shape` elements per axis).
    func run(_ input: [Float], shape: [Int64]) throws -> Output {
        let expected = shape.reduce(1, *)
        guard expected > 0, Int64(input.count) == expected else {
            throw ModelError.invalidInput("\(input.count) values for shape \(shape)")
        }
        var values = input
        return try values.withUnsafeMutableBufferPointer { buffer in
            var inputValue: OpaquePointer?
            try Self.check(api, api.pointee.CreateTensorWithDataAsOrtValue(
                memoryInfo, buffer.baseAddress, buffer.count * MemoryLayout<Float>.stride,
                shape, shape.count, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputValue))
            defer { if let inputValue { api.pointee.ReleaseValue(inputValue) } }

            let inputs: [OpaquePointer?] = [inputValue]
            var outputs: [OpaquePointer?] = [nil]
            defer { if let value = outputs[0] { api.pointee.ReleaseValue(value) } }

            try inputName.withCString { cInput in
                try outputName.withCString { cOutput in
                    let inputNames: [UnsafePointer<CChar>?] = [cInput]
                    let outputNames: [UnsafePointer<CChar>?] = [cOutput]
                    try Self.check(api, api.pointee.Run(session, nil, inputNames, inputs, 1, outputNames, 1, &outputs))
                }
            }
            guard let value = outputs[0] else { throw ModelError.invalidOutput("run produced no output") }

            var info: OpaquePointer?
            try Self.check(api, api.pointee.GetTensorTypeAndShape(value, &info))
            guard let info else { throw ModelError.invalidOutput("no tensor shape") }
            defer { api.pointee.ReleaseTensorTypeAndShapeInfo(info) }

            var rank = 0
            try Self.check(api, api.pointee.GetDimensionsCount(info, &rank))
            var dimensions = [Int64](repeating: 0, count: rank)
            try Self.check(api, api.pointee.GetDimensions(info, &dimensions, rank))
            var count = 0
            try Self.check(api, api.pointee.GetTensorShapeElementCount(info, &count))
            guard count > 0 else { return Output(shape: dimensions, data: []) }

            var raw: UnsafeMutableRawPointer?
            try Self.check(api, api.pointee.GetTensorMutableData(value, &raw))
            guard let raw else { throw ModelError.invalidOutput("no tensor data") }
            let floats = raw.assumingMemoryBound(to: Float.self)
            return Output(shape: dimensions, data: Array(UnsafeBufferPointer(start: floats, count: count)))
        }
    }

    private static func check(_ api: UnsafePointer<OrtApi>, _ status: OpaquePointer?) throws {
        guard let status else { return }
        defer { api.pointee.ReleaseStatus(status) }
        let message = api.pointee.GetErrorMessage(status).map { String(cString: $0) } ?? "unknown error"
        throw ModelError.ortError(message)
    }
}
#endif
