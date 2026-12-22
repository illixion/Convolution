---
paths:
  - "Hypnos/Hypnos/Views/PhotoWindowView.swift"
  - "Hypnos/Hypnos/Views/SharedPhotoWindowView.swift"
  - "Hypnos/Hypnos/Views/Pictures/Photo*"
  - "Hypnos/Hypnos/Views/Pictures/MetalImageView.swift"
  - "Hypnos/Hypnos/Views/Pictures/Spatial3D*"
  - "Hypnos/Hypnos/Views/Pictures/QuickLook3DView.swift"
  - "Hypnos/Hypnos/Views/ZoomPan.swift"
  - "Hypnos/Hypnos/Model/PhotoWindow*"
  - "Hypnos/Hypnos/Services/WindowResizeCoalescer.swift"
  - "Hypnos/Hypnos/Services/WindowSizeNudge.swift"
  - "Hypnos/Hypnos/Services/MetalImageRenderer.swift"
  - "Hypnos/Hypnos/Services/BackgroundRemov*"
  - "Hypnos/Hypnos/Services/AutoEnhanceCache.swift"
  - "Hypnos/Hypnos/Services/ImageEnhancementTracker.swift"
  - "Hypnos/Hypnos/Services/Spatial3DImageHandoff.swift"
  - "Hypnos/Hypnos/Shaders.metal"
---

# Hypnos: photo viewer, image display, spatial 3D

Moved out of `CLAUDE.md`. Window sizing, the GPU 2D path, deep colour and `ImagePresentationComponent`.

## Photo Viewer Architecture
All three photo viewer windows share the same rendering components:
- **PhotoDisplayView** - Shared image display with four rendering paths (in priority order): animated GIF (HEVC video player), RealityKit 3D (`ImagePresentationComponent`), GPU-backed 2D (`MetalImageView` with `MTLTexture`), and fallback UIImage. Two overlays sit on the 2D path: Diorama and AI 3D (below). Manages window sizing, swipe navigation, and resize-triggered re-downsampling.
- **Window sizing goes through `WindowResizeCoalescer`** (`Services/`), and every new geometry request in the photo viewer must too. visionOS has no window-*position* API — `requestGeometryUpdate` carries only a size and the system decides where the resized window lands — so each granted resize is also an uncorrectable move. A pushed viewer shares the gallery's scene (`pushWindow` swaps content in place), so that move is the grid window walking around the room. Six triggers compute the same target size for one image open (branch `.onAppear`, `imageAspectRatio` change, load completion, end of swipe, `setUniformResizing`, the 0.5s verification pass); they are redundant as *requests*, not as triggers, so the coalescer sends the first and drops the restatements. Its evidence test is **not** "the window is the size I asked for": a requested size and the scene geometry that comes back differ by the chrome insets (the same mismatch `WindowSizeNudge` documents as a size ratchet), so it compares the scene geometry against itself — sampled before each request, and a restatement dropped only if the window has moved since. A window that has *not* moved means the request did nothing or was dropped, indistinguishable from here, so it goes through. Callers holding read-back evidence that a grant is wrong pass `force: true` and bypass the dedupe entirely: `verifyWindowSizeMatchesContent` (measured >5% mismatch) and the immersive verifier.
- **Immersive 3D always asks for the largest window the platform will give.** `requestVerifiedImmersiveResize` fits the image into a 3000x3000 box, which is always clamped (~2700x1360, height far tighter), so its request never equals its own grant — hence `force: true` and hence the verifier can't use "grant == request" as its settle test. It watches instead: a re-request needs *evidence* the grant is wrong — either the wrong shape (aspect mismatch: a competing request stomped ours) or the window still sitting at the scene-space size it had before the request across two samples (the request never landed). An aspect-correct grant still growing toward the ceiling is watched, not pushed; the old seeding made that case re-request on every single immersive entry. Entering and leaving immersive is inherently 2+ window moves, so on a pushed window it is the biggest single displacement source. Exiting invalidates the coalescer — its memory is of a request made against immersive bounds and says nothing about the windowed geometry being restored.
- **PhotoOrnamentView** - Unified ornament bar with `PhotoViewerContext` enum (`.pushedFromGallery`, `.standalone`, `.shared`) controlling which buttons appear. Layout: `[Gallery] | [< N/M >] | [Slideshow] | [3D v] | [Info] | [Share] | [Adjustments] | [extras] | [Resolution]`. The 3D button is a Menu: **RealityKit 3D**, **RealityKit 3D (Immersive)**, in sideload builds (`HYPNOS_PRIVATE_API`) **Raw Splat 3D** and **Raw Splat 3D (Immersive)** (`PhotoWindowModel.isRawSplatMode`, applied through `updateExperimentalSpatial3DTuning`; in Raw Splat the Distance slider scales depth too, `spatial3DDepthScale`, and Adjustments' **Bring Closer** pulls the splat toward the viewer, `rawSplatForwardOffset`, with a front `preferredWindowClippingMargins`, only while the ornaments are hidden (it covered them; `placeSpatialPicture` animates it back behind the glass when they show). Pulled forward it blocks taps to the window (content in front of a window gets no input), so the window bar stays up and opening the Home View, which makes the scene inactive, brings the controls back. Settings → Photos → Default Viewing Mode offers both Raw Splat modes in those builds (`DefaultImageViewingMode.rawSplat3D*`, `selectable`; a build without the flag reads them as the stock modes, `resolvedForBuild`); the two-pass portal keeps z scale 1 and no translation, which broke its disparity), **Diorama**, **AI 3D** (always last), then 2D. Menus spell "RealityKit" out; "RK" is only the short form, used in the button's tooltip (`threeDMenuHelp`) and the slideshow's (`Slideshow3DMode.shortLabel`). The persisted raw values (`spatial3D`, `spatial3DImmersive`) predate the names and stay. The Adjustments button opens `VisualAdjustmentsPopover`, the single home for all image enhancements: brightness/contrast/saturation/sharpen/opacity, auto-enhance, background removal, **and flip**. There is no "More" (triple-dot) menu — context-specific items (Pop Out when pushed, Save when shared) render inline as icon-only buttons via the `extraMenuItems` closure (at most one per context, so a drop-down would be single-item). The Info button opens `MediaDetailSheet` as a sheet.
- **PhotoWindowModel** - Per-window state, split across extension files by concern (see App Structure in `CLAUDE.md`). Created with `@State` in each wrapper view. Primary display property is `displayTexture: MTLTexture?` with `displayImage: UIImage?` as fallback. Cached texture variants: `backgroundRemovedTexture`, `originalDisplayTexture`, `autoEnhancedDisplayTexture`, `preAutoEnhanceDisplayTexture`.

The two thin wrapper views:
- **PhotoWindowView** - Handles both pushed and standalone modes via `wasPushed` parameter. Pushed mode: opened via `pushWindow` from gallery, dismisses back to gallery, has pop-out menu item. Standalone mode: opened via `openWindow` as independent pop-out window, has gallery button.
- **SharedPhotoWindowView** - Opens for images received via share sheet. Has save menu item and cache cleanup.

**Important pattern:** `PhotoWindowModel.init` must be side-effect-free because SwiftUI may re-create the view struct multiple times while `@State` discards duplicate models. All side effects (window count tracking, image loading tasks) are deferred to the `start()` method called from `onAppear`.

## Animated pictures
GIF, animated WebP and animated JXL play in WebKit (`AnimatedImageWebView`), GIF and JXL through an HEVC conversion once
one is cached. **Stash lists an animated WebP as a `VideoFile`** (it reads such files with ffprobe), so `visualFileType`
alone can't decide `<video>` over `<img>`: a `<video>` element plays no WebP and the window showed nothing, transparent
(device, 2026-11-14, a 1000×1000 animated WebP with alpha). `isAnimatedWebVisual` (the `<video>` path) is set only when
the bytes aren't a picture ImageIO recognizes (`Data.isImageFile`: WebP, GIF, PNG/APNG, HEIC… yes; MP4 and WebM no).

## Image Display Strategy
- **Default (Dynamic Image Resolution on):** Images open in GPU-backed 2D mode using an `MTLTexture` with `.private` storage (not counted as dirty CPU memory by jetsam). The source is downsampled via `CGImageSource`, uploaded to GPU via `CIContext.render`, and displayed through `MetalImageView` (MTKView wrapper). Re-downsampled on window resize (1-second debounce, 20% threshold). RealityKit is only loaded when the user activates 3D mode.
- **Dynamic Image Resolution off:** Images load at full native resolution. No re-downsampling on resize.
- **Deep color preservation:** Images with >8 bits per component (e.g. 16-bit JXL) use `rgba16Float` textures with `extendedLinearDisplayP3` color space. Standard 8-bit images use `bgra8Unorm` with `deviceRGB`.
- **Auto-3D restore prompt:** If an image was previously viewed in 3D (tracked via `ImageEnhancementTracker`), a capsule prompt pill appears at the bottom of the viewer offering "Restore" or dismiss. Image always opens in 2D — restoration is opt-in. Controlled by `showAutoRestorePrompt` + `autoRestoreImmersive` on `PhotoWindowModel`. Dismisses automatically after 10s (`autoRestorePromptDismissTask`) and when the user navigates to a different image via `switchToImage`. Use `presentAutoRestorePrompt(immersive:)` / `dismissAutoRestorePrompt()` helpers rather than toggling the flag directly so the timer stays in sync.
- **Important:** When swapping `displayTexture` (e.g. toggling background removal or auto-enhance from in-memory cache), `imageAspectRatio` must always be updated from the new texture's dimensions. The Metal renderer stretches the texture to fill its view — aspect ratio is controlled externally by SwiftUI's `.aspectRatio()` modifier driven by `imageAspectRatio`.

## AI 3D
Full-size AI 3D uses RAVEMedia's `RAVEStereoPhotoView` and Vergence's
`StillStereoRenderer`: the video pipeline's per-eye warp, with nearest depth on
the window and background behind it. `RAVEDepthMesh` remains the raised thumbnail
presentation; the old `RAVEAIDepthPhotoView` is retained for other consumers.
- `PhotoWindowModel+AIDepth` decodes through `MetalImageRenderer.downsampledImage`,
  using the same `displayTargetDimension` as 2D, global max and per-photo override,
  then `StillStereoResolution`'s stereo working-set bound. The resolution readout
  reports the actual AI source. Resizes debounce, resolution/model changes reload,
  and memory-pressure downscale releases the presentation and restores it later.
- Photos infer their own full-precision depth via the pre-process model role
  (real-time fallback); they never borrow a thumbnail-cache map. Still refinement
  uses the shared edge-aware kernels without temporal state or luma snapping.
- RAVEMedia serializes bakes across windows, uses half-float extended-P3 colour
  through adjustment/warp, and presents the two eyes as half-float textures on one
  plane whose Shader Graph material picks a texture per eye (RAVESDK's `CLAUDE.md`,
  stereo stills). SDR and HDR photos take that one path. See "HDR photos" below. The usual flat image keeps sizing the window, remains
  until stereo is ready, and reappears for failures and transitions. Stereo
  stays on while ornaments and popovers are shown: the old relief-mesh fade
  workaround is unnecessary for depth that stays behind the window.
- `photoStereo` on the debug server reports dimensions/limits/readiness and can
  toggle AI 3D, a resolution override, or `separated` for the experimental
  antialiased disconnected renderer. The latter defaults off pending headset A/B.
- Pinch zoom remains off in AI 3D. The front input layer owns taps/swipes; normal
  photo sizing still goes through `WindowResizeCoalescer`.

Device checks confirmed natural recession and correct size. The shared video
window recess hid the photo behind its window; `RAVEVideoPlaneView.windowSurface`
now places it on the surface on every resize. Do not use the component's square
placeholder mesh as a readiness gate: it remained square while the photo was
visibly rendering. Further checks cover resize/ornament stability, colour,
transparency, transitions and thin structures. JXL decoder internals
can exceed the rendition budget; measure `_memory` on device. Do not infer a
Vision Pro memory ceiling or comfort result from Mac harness measurements.

## HDR photos
`HDRStills` decodes a photo with a gain map (iPhone and ISO 21496 HEICs) or a PQ/HLG
transfer as HDR, through ImageIO's `kCGImageSourceDecodeToHDR` (every decode in
`MetalImageRenderer` goes through `HDRStills.decodeOptions`). The picture is tone mapped
with Core Image's headroom filter to `targetHeadroom` (2.5, **measured on the AVP in a
photo window, 2026-10-27**: `photoHDRTest dots` keeps brightening to about 3-4x SDR white,
`patches` stops at about 2.5-3x, a brightness limiter; Oneiros's immersive test found 2x,
a different path) and uploaded as an `rgba16Float` texture, whose headroom is registered in
`MetalImageRenderer.headroom(of:)`. `MetalImageView` turns EDR on for such a texture
(`wantsExtendedDynamicRangeContent`, extended linear Display P3) and the shaders clamp at the
photo's own peak instead of 1.0. An SDR photo decodes as before.
- **AI 3D** gets the same tone-mapped picture as half-float (`aiDepthHeadroom`) and draws
  its eyes as `.hdrColor` textures through an unlit RealityKit material, which shows values
  above SDR white exactly as the flat EDR view does: a perfect match on device (2026-11-02).
  `VideoPlayerComponent` did not: PQ tone mapped to the declared peak, HLG muted the highlights
  the flat view clips (RAVESDK's `CLAUDE.md`, stereo stills, has the history).
  Slideshow AI 3D, auto-enhance, background removal and RealityKit 3D still decode SDR.
- **Many photos have no gain map**: the share sheet converts to JPEG unless Options is set
  to Current/Unmodified Original, and iPhones before the 12 never wrote one (an iPhone 11
  Pro Max HEIC is SDR). `photoStereoState` reports `flatHeadroom`/`aiHeadroom` per
  window: above 1 means the photo really decoded as HDR.
- **AI HDR** (Adjustments, sun icon; `GainMapHDR`, `PhotoWindowModel+AIHDR`): an SDR photo
  gets a gain map from GMNet (Liao et al., ICLR 2025, MIT; real-world checkpoint, peak 5x),
  converted by `scripts/convert-gainmap-model.py` and bundled as
  `Resources/GainMapGMNet.mlpackage` (fp16, ~4 MB, enumerated inputs about a megapixel plus
  a 256x256 thumbnail; GMNet's per-image depthwise conv is unrolled into shifted
  multiply-adds so it converts with constant weights). The model returns the linear
  multiplier per pixel; it is cached per photo URL and stretched over any decode, and the
  result is an extended linear P3 `CGImage` with `contentHeadroom` set, so the flat view and
  AI 3D take step 1's path unchanged. Shared textures key it as `<url>#aihdr`. Per image
  (`ImageEnhancementTracker`, only choices that differ from the default, when Remember Image
  Enhancements is on), defaulting to Settings → AI Features → AI HDR (`aiHDRPhotos`,
  `AppModel.aiHDRByDefault`); while that is on the model loads at launch (`prewarm`). Skipped
  for HDR, transparent, animated, auto-enhanced and background-removed pictures, on tvOS (no
  EDR), and on RealityKit 3D: `ImagePresentationComponent` takes only an image source and has
  no material, shader or dynamic-range hook (visionOS 27 SDK, checked 2026-10-28), so the
  toggle isn't offered there. **Device, 2026-10-27:**
  1.4 s for the first photo (model load), 0.63 s warm; the iPhone 11 sunset came out at
  headroom 3.5 (5 % of pixels above SDR white on the Mac, the sun and its glow).
  `photoAIHDR` (window, enabled, clearCache) toggles it; `photoStereoState` reports `aiHDR`.
- **`MetalImageView` sets the layer's colour space on every texture change** (EDR: extended
  linear P3; SDR: sRGB for `bgra8Unorm`, extended linear sRGB for half-float, MTKView's own
  picks). Once set by hand, MTKView stops choosing one when the pixel format changes, so
  restoring "what it had" left an 8-bit photo leaving AI HDR on an extended linear layer:
  blown out (device, 2026-10-28).
- **Screenshots from the headset are SDR** (8-bit, sRGB transfer): they can compare relative
  brightness but cannot measure HDR.
- **There is no HDR capture on the headset**: in-app ReplayKit capture fails on visionOS 27
  (`RPRecordingErrorDomain` -5833, "media services failure"), and ScreenCaptureKit's HDR modes
  are `API_UNAVAILABLE(visionos)`. A Mac doesn't stand in either: macOS composites HLG reference
  white at 2.87x the UI's white (ScreenCaptureKit HDR capture on an XDR display), not at it.
- Debug server: `photoHDR` (enabled, headroom) and `photoHDRTest` (`dots`, `patches`: a raw
  pattern through the flat EDR path; `dots3d`, `patches3d` through AI 3D; `dotsRK`, `patchesRK`
  on a plain RealityKit unlit plane, whose texture semantic and tone map are tunables
  `ai3d.rkSemantic` / `ai3d.rkToneMap`; `flip` and `flipRK` alternate flat with AI 3D or the plane;
  `off`). The appstore's Debug › Panels › "AI 3D HDR" panel has buttons for them.

## Spatial 3D Images
Uses RealityKit's `ImagePresentationComponent` for 2D→3D conversion. States tracked via `Spatial3DImageState` enum: notGenerated → generating → generated. `ImagePresentationComponent` is a black-box component — it manages its own geometry and materials internally, so there's no direct access to its mesh or rendering pipeline.

**visionOS limitation:** `PostProcessEffect` / `PostProcessEffectContext` are unavailable on visionOS. Custom post-processing on `RealityView` content must use SwiftUI-level modifiers (`.mask()`, `.overlay()`) instead.

## Viewer HUD

The visionOS photo/shared-photo/slideshow scene roots use RAVEUI's
`raveViewerHUDWindow`, with `RAVEViewerHUDScene` declared by `HypnosApp`.
The live hosting view moves into the head-following attachment; models, media
players and tasks are retained. `raveViewerControls` switches the existing
ornament to inline HUD controls. Scene actions cross through `raveWindowShell`
and `raveViewerHUD`; source-window geometry comes from the portal. Never send
window geometry requests while in HUD. A photo aspect change during HUD is
applied through `WindowResizeCoalescer` on return. The source window retains a
return control, including when the system's attachment controls are unavailable.

**RealityKit 3D in the HUD** (2026-11-14): an `ImagePresentationComponent`
shows nothing inside the HUD's attachment (RealityKit 3D and its immersive mode
were transparent on the device), and a RealityView moved there and back left the
window white. So in the HUD `PhotoDisplayView` swaps the window's RealityView for
`hudSpatialPicture`, a clear stand-in (taps, swipes, size), and lends
`contentEntity` to the HUD's space through the portal's `spatialContent`
(`fitSpatialContent` scales it into the viewer's area, with the Distance scale,
and sets it `photo.hudSpatialRecess` behind the attachment, 5 cm by default: at
the attachment's plane it covered the HUD's controls). Taps come through the
portal's tap plane (`onSpatialContentTap`), since the clear stand-in takes none.
The stand-in gives the picture back only on a real exit (left the HUD or 3D):
the churn below re-created it, and the old one's onDisappear took back what the
new one had just lent, leaving the picture in no scene. The window makes a new
RealityView on return, which adopts the component as it is
(`spatialPictureLentToHUD`) instead of `createImagePresentationComponent`'s
path for an existing component, which resets the mode to mono.

**The HUD's forearm remote** (`Views/Pictures/PhotoSleeveRemote.swift`): the
HUD's controls by hand, without reaching for the bar. While a photo is there the
wearer gets the shared `ForearmSleeve`
(`Views/Sleeve/`) with the photo remote: the picture's name and place, previous /
next, the chrome, Return to Window, 2D / RK 3D / Immersive / AI 3D, and an Adjust
page (brightness, contrast, saturation, opacity, Reset). Each press makes the
window's own call (`toggleRealityKit3D`, `showFlat`, the popover's slider curve);
a slider is committed (tracked, 3D re-baked) once let go. It is attached through
RAVEUI's `spaceDidOpen` / `spaceDidClose` on the HUD portal (`installHUDHooks`
in `PhotoDisplayView`); its switch and arm are the cinema's (Sound and Picture ›
Cinema). The HUD bar's slider is the picture's **opacity** (`PhotoHUDOpacitySlider`
through RAVEUI's `barControl`, in place of the HUD size slider): a RealityKit 3D
picture, Immersive above all, covers the view. The window's SwiftUI opacity doesn't
reach a picture lent to the HUD's space, so `fitSpatialPicture` puts an
`OpacityComponent` on it (taken off when it goes back). **A picture lent in
Immersive drew nothing** in the HUD's space, while one switched to Immersive there
drew right (device, 2026-11-14): `reenterImmersiveInHUD` shows it as RealityKit 3D
until it is in the space's scene, then Immersive again. Not yet seen on the headset.

**The HUD's frame** is laid out like the video HUD's (RAVEUI's viewer HUD, 2026-11-14):
one row under the picture with the grab bar in the middle, the Opacity slider on its
left and Recenter / Window on its right. The row hides with the ornaments
(`chromeFollowsControls`), and the grab bar, which looks like a window's bar, is
hidden while the picture is Immersive RealityKit 3D (user).

**Adjustments in the HUD** is a panel over the right of the picture: the button uses
`photoViewerPopover` (RAVEUI's `ravePlayerPopover` on visionOS), which in the HUD
hands its content to the portal's `presentation` (a plain popover only turned the
picture flat there and never showed, device 2026-11-14). Confirmed working on the
headset; its size by angle came after.

**A popover over a RealityKit 3D picture in the HUD flattens it** (`flattenForPopover(_:inHUD:)`, the
Adjustments and Info popovers; only when `viewerHUD.isInHUD`: the picture in the regular window, 3D or Immersive, is left alone, user 2026-11-15, even though an Immersive one may then cover the popover, device 2026-11-14): the spatial scene stands
out of the window and covered the popover (Immersive hid it entirely, device
2026-11-14). Only the component's own mode goes `.mono`; the generated scene stays
on it, the user's mode (`desiredViewingMode`) is kept, and closing the popover puts
it back through `applyDesiredViewingMode`. **Never use the 3D menu's 2D for this:**
`deactivate3DMode` lets the picture go and returning regenerates it (user). The
menus don't flatten (the 3D menu changes the mode itself, and `deactivate3DMode`
reads a flattened component as already flat). A re-bake under the popover (an
adjustment) generates flat and keeps Immersive as the choice only.

**Teardown waits** (`onTeardown`, `Support/TeardownOnDisappear.swift`): the
photo, shared-photo and slideshow windows clean up only once they have stayed
gone for a second. Inside the HUD wrapper SwiftUI reported `onDisappear` then
`onAppear` for a live photo window ~0.2 s after its first frame and at each
scene-phase change (device, 2026-11-14; `--inject` builds, cause not found: the
hosting view never left its window and the hosted root was not replaced), and
the immediate `cleanup()` left the window on its spinner for good. The pending
teardown is keyed by the window's model or value, not view state, which the pair
resets. A real close is still torn down at once by `SceneDelegate.onDisconnect`.

**Photo HUD stabilization, Raw Splat opacity and edges** (2026-11-18, user's ask; none of it seen on a headset yet):
- RAVEUI's viewer HUD used to hang from `AnchorEntity(.head)`, rigid. `RAVEViewerHUDPortal.stabilization` (0 = rigid, the default for other HUD users) makes it hang from `RAVEViewerHUDFollow`, an eased world-space head (ARKit device anchor, same time constants and lag limits as Cinema's `CinemaHUDFollow`/`HUDFraming.lagLimits`, which it duplicates in small). The photo HUD bar's second slider (`PhotoHUDBarControls`) is the Cinema HUD's persisted `Cinema.hudStabilization`, so the two HUDs share one setting.
- Opacity goes on every entity under the picture (`PhotoDisplayView.applyOpacity`), in the HUD and, for Raw Splat, in the window too (its SwiftUI opacity is then 1): the MXI mesh is made by the renderer below the picture's entity and the entity's own `OpacityComponent` didn't dim it.
- Saw teeth round Raw Splat's edges: `rawSplatEdgeDefaults` also sets `MXIWidthSegmentsOverride`/`MXIHeightSegmentsOverride` to 256 (finest depth-mesh grid). If the headset shows no change the cause is elsewhere (treatment mask, depth edge threshold).


## AI 3D plates on iPhone and iPad (2026-12-05)

AI 3D on iOS/iPadOS shows the picture as **depth plates** (`aiPlatesLayer` in `PhotoDisplayView`; the model is `PhotoWindowModel+AIDepth.buildAIDepthPlates`): RAVEMediaCore's `DepthPlateBuilder` splits the picture by depth into 5 plates, each carrying filled-in background under the nearer ones within a reach of 25 degrees; `RAVEPlatePhotoView` (RAVEMedia, RealityKit) draws them as alpha-tested (`opacityThreshold`, never blended) displaced grids under a fixed frontal camera, and the viewpoint is a vertex shear (`PlateRig`), so the picture does not foreshorten like a turntable. `RAVETiltParallax` (CoreMotion gravity relative to a 4 s rest pose) drives it; `plateTilt` sets it by hand in the simulator, `platesShow` / `platesHide` show a picture plus a depth PNG over the app without the gallery or a depth model, `inpaintModel` installs the fill model.
- **Fill:** learned (big-lama fp16 6-bit, 512 px windows, Settings > AI Features > Photo Background Fill, 40 MB from `Dadm-n/lama-dilated-coreml`) or the classical push-pull when the model is missing, the device is on battery, or memory is short (`RAVEInpaintModel.chooseCompute`). GPU measured 2026-12-05: Vision Pro load 1.5 s, crop 0.15 s, peak 391 MB; Mac 0.1 s. The Neural Engine is slower and bigger for this model (0.65 s, 1 GB, first compile 305 s), so it is only the on-battery choice after a one-off warm-up (`warmNeuralEngineIfNeeded`, memory-gated); the compiled model lives in Application Support.
- **Working size** shrinks until the made-up pixels fit 4 windows (`maxWindows`); classical fill at 1024 px takes ~0.4 s in a Release build.
- **Not done:** visionOS still uses the baked-eye stereo renderer (plates there need a device check of the alpha cutout and the head-tracked volume); plates are not rebuilt when the depth model is switched; no Mac view.

## PhotoWindowModel files

- **PhotoWindowModel.swift** - Per-window `@Observable` model for individual photo viewers. Contains all stored properties, init/start lifecycle, core image loading pipeline, interaction tracking, shared utilities, and resource cleanup. Split into extension files by concern:
  - **PhotoWindowModel+VisualAdjustments.swift** - Auto-enhance (3-tier cache), brightness/contrast/saturation adjustments, 3D adjustment preview with debounced reload
  - **PhotoWindowModel+Spatial3D.swift** - 3D mode activation/deactivation, `ImagePresentationComponent` creation, spatial 3D generation, viewing mode switching, resolution override
  - **PhotoWindowModel+BackgroundRemoval.swift** - Background removal pipeline: toggle, full-resolution processing, cache loading, resolution reloading, state management
  - **PhotoWindowModel+MemoryManagement.swift** - Idle downscale (release/thumbnail/restore), scene phase tracking, lightweight display transition
  - **PhotoWindowModel+GalleryNavigation.swift** - Gallery image switching, prev/next navigation, lazy loading pagination, rating/activity counter updates
  - **PhotoWindowModel+UIControls.swift** - Share sheet, UI auto-hide timers, image flip
  - **PhotoWindowModel+AIDepth.swift** - AI 3D: the depth-mesh viewing mode (RAVEMedia's `RAVEAIDepthPhotoView`), its source picture and depth map, and how it yields to the other modes
