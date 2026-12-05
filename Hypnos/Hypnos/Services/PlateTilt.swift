import DebugTrace
import RAVEMedia
import SwiftUI

#if os(iOS)
/// The tilt that moves AI 3D plates on iPhone and iPad: `RAVETiltParallax` on a device with motion
/// sensors, a manual offset (debug endpoint `plateTilt`) in the simulator.
@MainActor
final class PlateTilt {
    static let shared = PlateTilt()
    let tilt = RAVETiltParallax()
    private var users = 0

    func start() {
        users += 1
        #if os(iOS)
        if users == 1 { tilt.start() }
        #endif
    }

    func stop() {
        users = max(0, users - 1)
        #if os(iOS)
        if users == 0 { tilt.stop() }
        #endif
    }

    func register() {
        #if os(iOS)
        DebugSurface.shared.register([
            .command("plateTilt", "Set the AI 3D plates' viewing offset by hand (-1...1 each; clear=true returns to the motion sensor).",
                     parameters: [.number("x", "sideways", range: -1 ... 1), .number("y", "vertical", range: -1 ... 1), .boolean("clear", "use the sensor again")]) { [self] args in
                if args.bool("clear") == true { tilt.manualOffset = nil } else {
                    tilt.manualOffset = SIMD2(args.double("x") ?? 0, args.double("y") ?? 0)
                }
                return "offset \(tilt.offset.x), \(tilt.offset.y)"
            },
        ])
        #endif
    }
}

#endif

#if os(iOS)
import ImageIO
import Observation
import RAVEMediaCore
import VergenceApple

/// Debug: shows a picture and a depth PNG (paths readable by the simulator) as AI 3D plates over the
/// whole app, so the cutout, the fill and the camera can be checked without a depth model or the
/// gallery. Endpoints `platesShow`, `platesHide`.
@MainActor @Observable
final class PlateDebug {
    static let shared = PlateDebug()
    var output: RAVEPlateGenerator.Output?
    var id = UUID()

    func register() {
        DebugSurface.shared.register([
            .command("platesShow", "Show a picture with its depth PNG as AI 3D plates over the app. "
                + "compute: auto (policy), classical. Returns timing. Use plateTilt to move the camera.",
                     parameters: [.string("image", "image path", required: true), .string("depth", "depth PNG path (255 near)", required: true),
                                  .string("compute", "auto|classical"), .integer("longSide", "working long side", range: 256 ... 2048)]) { [self] args in
                guard let imagePath = args.string("image"), let depthPath = args.string("depth"),
                      let image = Self.load(imagePath), let depthImage = Self.load(depthPath) else { return "could not read the files" }
                let depth = Self.depthMap(depthImage)
                var settings = RAVEPlateGenerator.Settings()
                if let side = args.int("longSide") { settings.workingLongSide = side }
                if let c = args.string("compute"), let forced = RAVEInpaintModel.Compute(rawValue: c) { settings.compute = forced }
                let output = try await RAVEPlateGenerator.generate(image: image, depth: depth, settings: settings,
                                                                   forceClassical: false)
                self.output = output; id = UUID()
                let filled = output.plates.plates.map(\.filledPixels)
                return "compute \(output.compute.rawValue) \(Int(output.seconds * 1000)) ms, \(output.plates.width)x\(output.plates.height), filled \(filled)"
            },
            .command("inpaintModel", "The learned fill model for AI 3D plates: action install|delete|status.",
                     parameters: [.string("action", "install|delete|status")]) { args in
                switch args.string("action") {
                case "install": try await RAVEInpaintModel.install(); return "installed"
                case "delete": RAVEInpaintModel.delete(); return "deleted"
                default: return "installed \(RAVEInpaintModel.isInstalled), compute \(RAVEInpaintModel.chooseCompute().rawValue), neuralEngineWarm \(RAVEInpaintModel.isNeuralEngineWarm)"
                }
            },
            .command("platesHide", "Remove the plates overlay.") { [self] _ in output = nil; return "hidden" },
        ])
    }

    private static func load(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func depthMap(_ image: CGImage) -> StillDepthMap {
        let w = image.width, h = image.height
        var gray = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return StillDepthMap(width: w, height: h, values: gray)
    }
}

struct PlateDebugOverlay: View {
    @State private var debug = PlateDebug.shared
    var body: some View {
        if let output = debug.output {
            ZStack {
                Color.black.ignoresSafeArea()
                RAVEPlatePhotoView(plates: output.plates, contentID: debug.id, viewOffset: PlateTilt.shared.tilt.offset)
                    .aspectRatio(CGFloat(output.aspect), contentMode: .fit)
            }
            .onAppear { PlateTilt.shared.start() }
            .onDisappear { PlateTilt.shared.stop() }
        }
    }
}
#endif
