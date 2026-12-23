---
paths:
  - "Hypnos/Hypnos/Services/MetalImageRenderer.swift"
  - "Hypnos/Hypnos/Shaders.metal"
  - "Hypnos/Hypnos/Views/Pictures/MetalImageView.swift"
  - "Hypnos/Hypnos/Services/NativeVideoDecodeProbe.swift"
  - "Hypnos/Hypnos/Services/MatroskaRemux/**"
  - "Hypnos/Hypnos/Services/Loopback/**"
  - "Hypnos/Hypnos/Services/StashAPIClient.swift"
  - "Hypnos/Hypnos/Services/ImageLoader.swift"
  - "Hypnos/Hypnos/Services/*Cache.swift"
  - "Hypnos/Hypnos/Services/CacheBudget.swift"
  - "Hypnos/Hypnos/Services/ThumbnailGenerator.swift"
  - "Hypnos/Hypnos/Services/BackgroundRemover.swift"
  - "Hypnos/Hypnos/Services/ImageEnhancementTracker.swift"
  - "Hypnos/Hypnos/Services/SharedMediaSaver.swift"
  - "Hypnos/Hypnos/Services/AppLogger.swift"
  - "Hypnos/Hypnos/Services/MemoryLedger.swift"
  - "Hypnos/Hypnos/Views/Settings/CacheSettingsSection.swift"
---

# Hypnos: services and memory management

Moved out of `CLAUDE.md`.

### Memory Management
- **Disk caches (`LRUDiskCache` + `CacheBudget`):** every on-disk cache (images, thumbnails, auto-enhance, bg-removal, GIF-HEVC, thumbnail dioramas) shares one engine: incremental size tracking (no per-write directory enumeration; counter resynced on each eviction pass), LRU eviction to 80% of cap, mtime touch on read. A cache directory can be removed while the app runs (seen on the Vision Pro, 2026-12-23: no `ImageCache`, so no remote picture opened), so every write calls `engine.ensureDirectory()` first. Caps derive from device storage: the Settings cache preset (Standard/Large/Maximum = 10/18/30% of capacity, `CacheSizePreset`) × per-domain share (`CacheBudget.Domain`), bounded by a 15 GB free-space floor that pushes caps below current usage when the disk fills (caches actively give space back). Engine hook: `evictsFirst` (auto-enhance/bg-removal entries are xattr-tagged with their source's image-cache key and evict first once the original is gone; tag only set when the original is actually in DiskImageCache — local files are never tagged). Settings → Cache is the manager UI (`CacheSettingsSection`): preset picker, per-cache usage vs nominal cap, inline Clear, free space.
- **GPU-private textures:** 2D display uses `MTLTexture` with `.private` storage mode. These live in GPU memory (not dirty CPU pages), avoiding jetsam pressure. Apple Silicon applies automatic lossless compression to private textures (~30-50% savings).
- **`SendableTexture` wrapper:** `@unchecked Sendable` struct wrapping `MTLTexture` for crossing actor/Task boundaries, since `MTLTexture` protocol doesn't declare `Sendable`.
- **`DispatchSource` memory pressure:** `AppModel` monitors system memory pressure via `DispatchSource.makeMemoryPressureSource`. On critical pressure, evicts spatial-3D handoffs, clears the image memory cache and turns Smooth Motion off in every video window (`VideoWindowModel.shedMemoryForPressure`); photo windows downscale from the UIKit memory warning. On warning, nothing (the OS pages).
- **`.mappedIfSafe` data loading:** Disk cache reads use `Data(contentsOf:options:.mappedIfSafe)` for memory-mapped I/O where possible.
- **`autoreleasepool`:** Used around image decode/upload paths to promptly release transient Objective-C objects.
- `useLightweightDisplay` flag triggers all photo windows to switch from RealityKit to SwiftUI Image on memory warning
- `openPhotoWindowCount` tracks active photo windows; `memoryBudgetExceeded` gates new window creation
- `ImageLoader` uses NSCache with 512MB memory limit
- `PhotoWindowModel.cleanup()` explicitly releases GPU textures and image data on window dismiss

### Services
- **MetalImageRenderer** - Sendable singleton managing Metal device, command queue, CIContext, and two render pipeline states (8-bit bgra8Unorm and 16-bit rgba16Float). Creates GPU-private textures from CGImage, UIImage, or URL (with CGImageSource downsampling). Uses `CIContext.render` for correct handling of all source pixel formats and color spaces. Flips CIImage vertically before render (CIImage origin is bottom-left, Metal expects top-left).
- **Shaders.metal** - Vertex shader (procedural fullscreen quad, 6 vertices, no vertex buffer) + fragment shader (brightness/contrast/saturation adjustments matching SwiftUI modifiers).
- **MetalImageView** - `UIViewRepresentable` wrapping `MTKView`. Draw-on-demand mode (`isPaused=true`, `enableSetNeedsDisplay=true`). Transparent background. Auto-detects deep color textures and switches framebuffer format and pipeline state.
- **NativeVideoDecodeProbe** - Shared "can AVFoundation decode this URL?" check (`AVURLAsset.isPlayable` + a non-empty video track, trusting `isPlayable` alone for `.m3u8` since HLS exposes video via `AVAssetVariant`), plus a timeout-bounded overload. Being decodable is what unlocks the native Metal player and real-time fake-3D. Used by `VideoWindowModel.resolvePlaybackRenderer` and `SlideshowEngine.resolvePseudo3DTarget`.
- **MatroskaRemuxService** - An MKV/WebM original the native player can't open (AVFoundation decodes VP9, HEVC, Opus… but not that container), remuxed losslessly to fragmented-MP4 HLS on the device by the app-local `Packages/MatroskaRemux` (Foundation only; `swift test` there) and served from **LoopbackHTTPServer** (127.0.0.1, which also serves YouTube's composed masters). Tried after a failed decode probe, before WebKit and the Stash transcode, on every platform. A server's file is read in pieces as the player asks, never whole, and the file's subtitle tracks are read near the playhead the same way (`SubtitleSource.matroska`). See "Matroska remux" in `.claude/rules/hypnos-video-window.md`
- **StashAPIClient** - Actor for GraphQL communication with Stash server
- **ImageLoader** - Actor-based image loader with NSCache and disk cache
- **DiskImageCache** - Persistent disk caching (excluded from backup). Files stored as SHA256 hashes with `.heic` extension.
- **ThumbnailCache** - HEIC-format thumbnail cache
- **ThumbnailGenerator** - Generates thumbnails and performs CGImageSource downsampling
- **BackgroundRemover** - Actor using Vision `VNGenerateForegroundInstanceMaskRequest` + CIFilter blendWithMask for background removal with auto-crop of transparent margins
- **BackgroundRemovalCache** - HEIC-format persistent cache for background-removed images (separate from main disk cache)
- **AutoEnhanceCache** - Persistent cache for auto-enhanced images
- **ImageEnhancementTracker** - Tracks per-image viewing mode (mono/backgroundRemoved/autoEnhanced/spatial3D) for auto-restoration on reopen
- **SharedMediaCache** - Temporary storage for share sheet media
- **SharedMediaSaver** - Saves shared media to Documents folder
- **AppLogger** - One DebugTrace `DebugLogger` per domain (os.Logger's API; lines also land in DebugTrace's in-memory ring for the in-app console and debug traces). Privacy follows os_log's default — strings private unless marked — and the rules are in `AppLogger`'s doc comment: `.public` only for app-defined values, `.private(mask: .hash)` for server/library ids, `.sensitive` for credentials. `error.logCode` gives the public domain + code next to a private `localizedDescription`
