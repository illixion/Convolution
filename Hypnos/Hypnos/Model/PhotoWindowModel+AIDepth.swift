/*
 Hypnos - Photo Window Model: AI 3D

 AI 3D uses the shared stereo warp with the nearest content on the window
 and the background behind it. Full-size photos infer their own precise depth,
 guided by the selected pre-process model, independently of thumbnail caches.
 Resolution follows the normal viewer policy plus a stereo working-set bound.
 It remains mutually exclusive with RealityKit 3D, Diorama and background
 removal, and follows gallery navigation.
 */

import DebugTrace
import Foundation
import ImageIO
import RAVEMedia
import RealityKit
import SwiftUI

extension PhotoWindowModel {

    /// Whether a real-time depth model is installed to run AI 3D.
    var isAIDepthAvailable: Bool {
        RAVEStillDepthEstimator.shared.isModelAvailable
    }

    /// The 3D menu's AI 3D item.
    func toggleAIDepth() async {
        recordInteraction()
        await setAIDepthMode(!isAIDepthMode)
    }

    /// Set AI 3D explicitly. Turning it on leaves the RealityKit 3D modes,
    /// Diorama and background removal first.
    /// Keeps the depth model warm while this window is in AI 3D, or will be
    /// for the next picture (the default viewing mode), so prev/next stays
    /// fast even when no main window is on a tab that asks for it.
    func refreshAIDepthWarmIntent() {
        let wants = isAIDepthMode || appModel.defaultImageViewingMode == .aiDepth
        AI3DWarmup.shared.setIntent(self, roles: wants ? [AI3DWarmup.stillRole] : [])
    }

    func setAIDepthMode(_ on: Bool, trackChange: Bool = true) async {
        defer { refreshAIDepthWarmIntent() }
        guard on else {
            exitAIDepthMode()
            if trackChange { await trackViewingMode(.mono) }
            return
        }
        guard !isAIDepthMode, !isAnimatedImage else { return }
        exitPackedStereo()
        if is3DMode || desiredViewingMode != .mono {
            await switchToViewingMode(.mono, trackChange: false)
        }
        // Not through setDioramaMode(false): that records 2D as this image's
        // remembered mode, and AI 3D is about to record itself.
        isDioramaMode = false
        if backgroundRemovalState == .removed {
            restoreOriginalBackground()
        }
        if backgroundRemovalState != .original {
            clearBackgroundRemovalState()
        }
        let url = imageURL
        guard await ensureAIDepthLoaded(), imageURL == url else { return }
        // Another mode may have been picked while the depth was being made.
        guard !is3DMode, desiredViewingMode == .mono, !isDioramaMode,
              backgroundRemovalState == .original else { return }
        isAIDepthMode = true
        if trackChange { await trackViewingMode(.aiDepth) }
    }

    /// Leave AI 3D without recording anything: the caller is switching to
    /// another mode, which records itself.
    func exitAIDepthMode() {
        aiDepthTask?.cancel()
        aiDepthTask = nil
        isProcessingAIDepth = false
        guard isAIDepthMode || aiDepthSource != nil else { return }
        isAIDepthMode = false
        // Release decoded colour; a later engage infers with the active model.
        aiDepthPresentationReady = false
        aiDepthSourceDimension = 0
        aiDepthSource = nil
        aiDepthHeadroom = 1
        aiDepthPlates = nil
        aiSplatScene = nil
    }

    /// Decode the mesh's picture and find or make the depth map. Returns
    /// whether both are ready for the current image.
    @discardableResult
    func ensureAIDepthLoaded() async -> Bool {
        if aiDepthSource != nil, aiDepthMap != nil { return true }
        if aiSplatScene != nil { return true }
        if let running = aiDepthTask { return await running.value }
        guard let data = currentImageData else {
            AppLogger.photoWindow.warning("No image data available for AI 3D")
            return false
        }
        let url = imageURL
        let target = aiDepthTargetDimension()
        let aiHDRKey = aiHDREnabled ? url.absoluteString : nil
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            self.isProcessingAIDepth = true
            defer { self.isProcessingAIDepth = false }
            let decoded = await Task.detached(priority: .userInitiated) {
                Self.decodeAIDepthSource(data, maxPixelSize: target, aiHDRKey: aiHDRKey)
            }.value
            guard !Task.isCancelled, self.imageURL == url, let decoded else { return false }
            #if os(visionOS)
            // Compute Assist's 3D Gaussians when a host can make them; infer the front depth map
            // in parallel so hybrid mode gets crisp DAv2/DepthPro2 silhouettes with zero added latency
            // (and fallback to device depth is instant if Compute Assist returns nil).
            if Self.usesComputeAssistSplats {
                let source = decoded.image
                async let splatResult = Self.computeAssistSplats(for: data, key: url.absoluteString)
                async let depthResult = RAVEStillDepthEstimator.shared.depth(for: source, photoQuality: true)
                let (scene, map) = await (splatResult, depthResult)
                guard !Task.isCancelled, self.imageURL == url else { return false }
                if let scene {
                    self.aiDepthSourceDimension = target
                    self.aiDepthPresentationReady = false
                    self.aiDepthSource = source
                    self.aiDepthHeadroom = decoded.headroom
                    self.aiDepthMap = map
                    self.aiSplatScene = scene
                    return true
                }
                if let map {
                    self.aiDepthSourceDimension = target
                    self.aiDepthPresentationReady = false
                    self.aiDepthSource = source
                    self.aiDepthHeadroom = decoded.headroom
                    self.aiDepthMap = map
                    if Self.usesAIPlates {
                        await self.buildAIDepthPlates(source: source, map: map, url: url)
                    }
                    return true
                }
                AppLogger.photoWindow.warning("AI 3D has no depth for this image")
                return false
            }
            guard !Task.isCancelled, self.imageURL == url else { return false }
            #endif
            let source = decoded.image
            // Full-size photos never borrow depth inferred from a thumbnail.
            let map = await RAVEStillDepthEstimator.shared.depth(for: source, photoQuality: true)
            guard !Task.isCancelled, self.imageURL == url, let map else {
                if !Task.isCancelled { AppLogger.photoWindow.warning("AI 3D has no depth for this image") }
                return false
            }
            self.aiDepthSourceDimension = target
            self.aiDepthPresentationReady = false
            self.aiDepthSource = source
            self.aiDepthHeadroom = decoded.headroom
            self.aiDepthMap = map
            if Self.usesAIPlates {
                await self.buildAIDepthPlates(source: source, map: map, url: url)
            }
            return true
        }
        aiDepthTask = task
        let loaded = await task.value
        aiDepthTask = nil
        return loaded
    }

    /// visionOS: AI 3D asks Compute Assist for the picture as 3D Gaussians first (Settings > AI Features >
    /// Compute Assist for AI 3D Photos, on by default). Without a host that makes them, AI 3D is made here.
    nonisolated static var usesComputeAssistSplats: Bool {
        #if os(visionOS)
        HypnosDefaults.store.object(forKey: computeAssistSplatsKey) as? Bool ?? true
        #else
        false
        #endif
    }
    nonisolated static let computeAssistSplatsKey = "aiDepthComputeAssistSplats"

    /// The picture's Gaussians from the first Compute Assist host that makes them, or nil (none
    /// configured or reachable, no SHARP model there, a failure). The last two are kept, so going
    /// back a picture doesn't ask again.
    static func computeAssistSplats(for data: Data, key: String) async -> GaussianSplatScene? {
        if let cached = SplatCache.shared.scene(for: key) { return cached }
        guard let coordinator = await AnalysisCoordinator.resolve() else { return nil }
        let started = Date()
        let picture = await Task.detached(priority: .userInitiated) { Self.splatPicture(from: data) }.value
        guard let picture else { return nil }
        do {
            let body = try await coordinator.splat(picture: picture)
            let scene = try await Task.detached(priority: .userInitiated) { try GaussianSplatScene(decoding: body) }.value
            AppLogger.photoWindow.info("AI 3D: \(scene.splats.count, privacy: .public) Gaussians from Compute Assist, \(body.count / 1_000_000, privacy: .public) MB in \(Date().timeIntervalSince(started), format: .fixed(precision: 1), privacy: .public) s")
            SplatCache.shared.store(scene, for: key)
            return scene
        } catch {
            AppLogger.photoWindow.info("AI 3D: Compute Assist made no Gaussians (\(error.logCode, privacy: .public)); using the device's depth")
            return nil
        }
    }

    /// The picture as a JPEG no larger than SHARP's 1536-pixel input, the right way up.
    nonisolated static func splatPicture(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    /// iPhone and iPad always; visionOS while Settings > AI Features > AI 3D Plates is on (the baked-eye
    /// renderer stays the default there).
    nonisolated static var usesAIPlates: Bool {
        #if os(iOS)
        true
        #elseif os(visionOS)
        HypnosDefaults.store.bool(forKey: aiPlatesVisionKey)
        #else
        false
        #endif
    }
    nonisolated static let aiPlatesVisionKey = "aiDepthPlatesVision"

    /// The plates for the current picture and depth. Failing is fine: the flat picture stays.
    func buildAIDepthPlates(source: CGImage, map: StillDepthMap, url: URL) async {
        isBuildingAIDepthPlates = true
        defer { isBuildingAIDepthPlates = false }
        do {
            let output = try await RAVEPlateGenerator.generate(image: source, depth: map)
            guard imageURL == url else { return }
            aiDepthPlates = output
            // Pay the Neural Engine's one-time compile while the device is idle on power, so the battery path is ready.
            if RAVEMemoryProbe.isOnExternalPower() {
                Task.detached(priority: .background) { await RAVEInpaintModel.warmNeuralEngineIfNeeded() }
            }
        } catch {
            AppLogger.photoWindow.warning("AI 3D plates failed: \(error.logCode, privacy: .public)")
        }
    }

    /// Clear the in-memory AI 3D state. Called when switching to a different
    /// image and on cleanup.
    func clearAIDepthState() {
        aiDepthTask?.cancel()
        aiDepthTask = nil
        aiDepthPresentationReady = false
        aiDepthSourceDimension = 0
        aiDepthSource = nil
        aiDepthHeadroom = 1
        aiDepthMap = nil
        aiDepthPlates = nil
        aiSplatScene = nil
        isProcessingAIDepth = false
        isAIDepthMode = false
    }

    /// Respect the normal viewer target first, then bound the stereo working set.
    func aiDepthTargetDimension() -> Int {
        var width = Int(nativeImageDimensions?.width ?? 8192)
        var height = Int(nativeImageDimensions?.height ?? 8192)
        if let data = currentImageData,
           let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? width
            height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? height
        }
        let requested = displayTargetDimension(nativeMaxDimension: CGFloat(max(width, height)))
        return StillStereoResolution.longSide(width: width, height: height, requested: Double(requested))
    }

    func reloadAIDepthModelIfNeeded() async {
        guard isAIDepthMode, let source = aiDepthSource else { return }
        let url = imageURL
        let map = await RAVEStillDepthEstimator.shared.depth(for: source, photoQuality: true)
        guard !Task.isCancelled, isAIDepthMode, imageURL == url, let map else { return }
        aiDepthMap = map
    }

    /// The existing resize debounce and resolution controls both enter here.
    /// Reuse the depth estimate: changing colour resolution doesn't change its UVs.
    func reloadAIDepthSourceIfNeeded() async {
        guard isAIDepthMode, !showsDebugPattern, let data = currentImageData else { return }
        let target = aiDepthTargetDimension()
        let ratio = Double(target) / Double(max(aiDepthSourceDimension, 1))
        guard target < aiDepthSourceDimension || ratio >= 1.2 else { return }
        let url = imageURL
        let aiHDRKey = aiHDREnabled ? url.absoluteString : nil
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.decodeAIDepthSource(data, maxPixelSize: target, aiHDRKey: aiHDRKey)
        }.value
        guard !Task.isCancelled, isAIDepthMode, imageURL == url,
              aiDepthTargetDimension() == target, let decoded else { return }
        aiDepthSourceDimension = target
        aiDepthSource = decoded.image
        aiDepthHeadroom = decoded.headroom
    }

    /// Oriented, downsampled decode. An HDR photo comes back tone mapped to
    /// the display's headroom (`HDRStills`), with that headroom; SDR is 1.
    /// With `aiHDRKey` an SDR photo gets its generated gain map first.
    nonisolated static func decodeAIDepthSource(_ data: Data, maxPixelSize: Int, aiHDRKey: String?) -> (image: CGImage, headroom: Float)? {
        guard var image = MetalImageRenderer.downsampledImage(from: data, maxDimension: CGFloat(maxPixelSize))?.cgImage else {
            return nil
        }
        if let aiHDRKey, let generated = aiHDRImage(from: image, key: aiHDRKey) { image = generated }
        return HDRStills.toneMappedImage(image) ?? (image, 1)
    }
}

/// The last two pictures' Compute Assist Gaussians (~40 MB each), by picture.
@MainActor
final class SplatCache {
    static let shared = SplatCache()
    private var entries: [(key: String, scene: GaussianSplatScene)] = []

    func scene(for key: String) -> GaussianSplatScene? {
        entries.first { $0.key == key }?.scene
    }

    func store(_ scene: GaussianSplatScene, for key: String) {
        entries.removeAll { $0.key == key }
        entries.insert((key, scene), at: 0)
        if entries.count > 2 { entries.removeLast(entries.count - 2) }
    }

    func clear() { entries.removeAll() }
}
