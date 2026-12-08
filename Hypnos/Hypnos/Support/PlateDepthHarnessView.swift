#if os(visionOS) && DEBUG
import CoreGraphics
import Foundation
import ImageIO
import RAVEMedia
import RAVEMediaCore
import RealityKit
import SwiftUI
import VergenceApple

/// VisionOS simulator test harness for investigating AI 3D plate depth & negative-Z window clipping.
/// Launch with `-PlateDepthHarness [-PlateDepthHarnessMode probe|plates] [-PlateDepthHarnessBackMargin <pt>] [-PlateDepthHarnessOut <path>]`.
struct PlateDepthHarnessView: View {
    @Environment(\.physicalMetrics) private var metrics
    @Environment(\.windowClippingMargins) private var clippingMargins

    @State private var probeRoot = Entity()
    @State private var platesOutput: RAVEPlateGenerator.Output?
    @State private var reportWritten = false

    private let mode: String = Self.arg("-PlateDepthHarnessMode") ?? "probe"
    private let backMargin: CGFloat? = Self.arg("-PlateDepthHarnessBackMargin").flatMap { Double($0) }.map { CGFloat($0) }
    private let outPath: String? = Self.arg("-PlateDepthHarnessOut")

    private static func arg(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    var body: some View {
        Group {
            if mode == "plates" {
                platesBody
            } else if mode == "portal" {
                portalProbeBody
            } else {
                probeBody
            }
        }
        .preferredWindowClippingMargins(.back, backMargin)
        .onChange(of: clippingMargins, initial: true) { _, margins in
            logLine("CLIPPING_MARGINS front=\(margins.front) back=\(margins.back) top=\(margins.top) bottom=\(margins.bottom) leading=\(margins.leading) trailing=\(margins.trailing) requestedBack=\(backMargin.map { String(Double($0)) } ?? "default")")
        }
    }

    private var portalProbeBody: some View {
        let bars: [(name: String, zMeters: Float, color: UIColor)] = [
            ("bar0_0cm_white",     -0.005, .white),
            ("bar1_-5cm_yellow",   -0.05,  .yellow),
            ("bar2_-10cm_red",     -0.10,  .red),
            ("bar3_-20cm_green",   -0.20,  .green),
            ("bar4_-35cm_cyan",    -0.35,  .cyan),
            ("bar5_-50cm_blue",    -0.50,  .blue),
            ("bar6_-75cm_magenta", -0.75,  .magenta),
        ]
        return GeometryReader { geometry in
            let size = geometry.size
            RealityView { content in
                let w = Float(metrics.convert(size.width, to: .meters))
                let h = Float(metrics.convert(size.height, to: .meters))
                let world = Entity()
                world.components.set(WorldComponent())
                let barW = w / Float(bars.count) * 0.8
                let barH = h * 0.8
                for (idx, bar) in bars.enumerated() {
                    let mesh = MeshResource.generatePlane(width: barW, height: barH)
                    var mat = UnlitMaterial(applyPostProcessToneMap: false)
                    mat.color = .init(tint: bar.color)
                    let entity = ModelEntity(mesh: mesh, materials: [mat])
                    entity.name = bar.name
                    let x = (Float(idx) + 0.5) / Float(bars.count) * w - w / 2
                    entity.position = SIMD3(x, 0, bar.zMeters)
                    world.addChild(entity)
                }
                let portal = ModelEntity(
                    mesh: .generatePlane(width: w, height: h),
                    materials: [PortalMaterial()]
                )
                portal.components.set(PortalComponent(target: world))
                content.add(world)
                content.add(portal)
            } update: { _ in
                guard !reportWritten else { return }
                reportWritten = true
                writeReport(["MODE=portal size=\(Int(size.width))x\(Int(size.height))pt"])
            }
            .frame(depth: 0, alignment: .front)
        }
    }

    private var probeBody: some View {
        // 7 vertical bars at distinct Z depths from +2 cm to -60 cm to test visionOS back-clipping.
        let bars: [(name: String, zMeters: Float, color: UIColor)] = [
            ("bar0_0cm_white",     0.00, .white),
            ("bar1_-3cm_yellow",  -0.03, .yellow),
            ("bar2_-6cm_red",     -0.06, .red),
            ("bar3_-9cm_green",   -0.09, .green),
            ("bar4_-12cm_cyan",   -0.12, .cyan),
            ("bar5_-15cm_blue",   -0.15, .blue),
            ("bar6_-20cm_magenta",-0.20, .magenta),
        ]
        return GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                RealityView { content in
                    probeRoot.children.removeAll()
                    let w = Float(metrics.convert(size.width, to: .meters))
                    let h = Float(metrics.convert(size.height, to: .meters))
                    let barW = w / Float(bars.count) * 0.8
                    let barH = h * 0.8
                    for (idx, bar) in bars.enumerated() {
                        let mesh = MeshResource.generatePlane(width: barW, height: barH)
                        var mat = UnlitMaterial(applyPostProcessToneMap: false)
                        mat.color = .init(tint: bar.color)
                        let entity = ModelEntity(mesh: mesh, materials: [mat])
                        entity.name = bar.name
                        let x = (Float(idx) + 0.5) / Float(bars.count) * w - w / 2
                        entity.position = SIMD3(x, 0, bar.zMeters)
                        probeRoot.addChild(entity)
                    }
                    content.add(probeRoot)
                } update: { _ in
                    guard !reportWritten else { return }
                    reportWritten = true
                    let ptPerM = 100.0 / metrics.convert(100, to: .meters)
                    var lines: [String] = []
                    lines.append("MODE=probe size=\(Int(size.width))x\(Int(size.height))pt ptPerMeter=\(String(format: "%.1f", ptPerM))")
                    lines.append("CLIPPING front=\(clippingMargins.front) back=\(clippingMargins.back) requestedBack=\(backMargin.map { String(Double($0)) } ?? "default")")
                    for child in probeRoot.children {
                        let b = child.visualBounds(relativeTo: nil)
                        lines.append("\(child.name): pos=\(child.position) boundsMin=\(b.min) boundsMax=\(b.max)")
                    }
                    writeReport(lines)
                }
                .frame(depth: 0, alignment: .front)
            }
        }
    }

    private var platesBody: some View {
        ZStack {
            Color.clear
            if let output = platesOutput {
                RAVEPlatePhotoView(plates: output.plates, contentID: "harness", cornerRadius: 24, onReady: {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        let ptPerM = 100.0 / metrics.convert(100, to: .meters)
                        var lines = [
                            "MODE=plates ptPerMeter=\(String(format: "%.1f", ptPerM))",
                            "CLIPPING front=\(clippingMargins.front) back=\(clippingMargins.back)",
                            "PLATES count=\(output.plates.plates.count) size=\(output.plates.width)x\(output.plates.height)",
                        ]
                        lines.append(contentsOf: RAVEPlatePhotoView.diagnosticState())
                        writeReport(lines)
                    }
                })
                    .aspectRatio(CGFloat(output.aspect), contentMode: .fit)
            }
        }
        .task {
            writeReport(["STEP=task_started"])
            guard platesOutput == nil else { return }
            if let imgPath = Self.arg("-PlateDepthHarnessImage"),
               let depthPath = Self.arg("-PlateDepthHarnessDepth"),
               let img = Self.loadCGImage(imgPath),
               let depthImg = Self.loadCGImage(depthPath) {
                let depth = Self.depthMap(depthImg)
                var settings = RAVEPlateGenerator.Settings()
                settings.workingLongSide = 384
                platesOutput = try? await RAVEPlateGenerator.generate(image: img, depth: depth, settings: settings, forceClassical: true)
            } else if let (img, depth) = Self.syntheticScene() {
                platesOutput = try? await RAVEPlateGenerator.generate(image: img, depth: depth, forceClassical: true)
            }
            writeReport(["STEP=plates_generated count=\(platesOutput?.plates.plates.count ?? -1)"])
        }
    }

    private static func loadCGImage(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    private static func depthMap(_ image: CGImage) -> StillDepthMap {
        let w = image.width, h = image.height
        var gray = [UInt8](repeating: 0, count: w * h)
        gray.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return StillDepthMap(width: w, height: h, values: gray)
    }

    private func logLine(_ s: String) {
        print("HARNESS: \(s)")
        fflush(stdout)
    }

    private func writeReport(_ lines: [String]) {
        for line in lines { logLine(line) }
        if let outPath {
            let text = lines.joined(separator: "\n") + "\n"
            try? text.write(toFile: outPath, atomically: true, encoding: .utf8)
        }
    }

    private static func syntheticScene(width w: Int = 256, height h: Int = 144) -> (CGImage, StillDepthMap)? {
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        var depth = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let near = (96..<160).contains(x) && (40..<104).contains(y)
                let mid = !near && (40..<216).contains(x) && (20..<124).contains(y)
                rgba[i * 4] = near ? 255 : 0
                rgba[i * 4 + 1] = mid ? 255 : 0
                rgba[i * 4 + 2] = (!near && !mid) ? 255 : 0
                rgba[i * 4 + 3] = 255
                depth[i] = near ? 1.0 : (mid ? 0.5 : 0.0)
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return (image, StillDepthMap(width: w, height: h, normalizedValues: depth))
    }
}
#endif
