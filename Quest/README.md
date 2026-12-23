# Convolution on Quest

An Android shell calling portable Swift, with a flat Stash Pictures and Albums
browser and Home-window and spatial presentations of Jellyfin playback. This
is a development app.

The [architecture review and parity roadmap](../docs/plans/quest-parity-roadmap.md)
records the current code-sharing gaps, correctness findings and ordered next steps.

## Architecture

- The Home window uses Meta VR Layout SDK and the Meta VR UI Set with a dark
  theme. A side rail holds Pictures, Albums, Library, Now Playing, On This
  Device and Settings, each with its own back stack; system Back pops it. The
  [UI redesign spec](../docs/plans/quest-ui-redesign.md) (§10) says which folder
  each screen lives in and lists the shared components.
- Pictures and Albums connect to Stash independently of Jellyfin. Enter the
  address and optional API key from either tab. The app keeps the key in
  Android Keystore-backed storage. Browse or search a paged photo grid, or
  open a Stash gallery from Albums. Tap a picture to view it and move through
  the results, including across page boundaries. Start a photo slideshow from
  the active search or album, or from the current photo. The viewer offers
  Brightness, Contrast and Saturation controls and a per-photo interval.
  Apple and Quest share the GraphQL requests and response models in
  RAVEMediaCore. The Quest slideshow runs in the Home window.

- `RAVESDK/RAVEMediaCore`: subtitle parsing, stream quality / stall rules,
  Jellyfin HTTP request construction, Up Next ordering and skip-segment policy.
  RAVEUI re-exports the shared models so Apple players retain their existing API.
- `RAVESDK/RAVEQuestCore`: dynamic Swift library exposing a UTF-8 JSON C ABI.
  The versioned boundary handles sign-in, paged catalogs and search, Jellyfin
  home shelves, playback planning, subtitles, favorite/watched changes, skip
  segment discovery and watch progress. Calls run on Android's worker executor
  through JNI; errors have stable codes and never include credentials.
- The Compose library uses a dark, high-contrast theme, a featured title and
  horizontal Jellyfin artwork shelves, with a detail page for resume/play and
  stream-quality choices. Shelves include Continue Watching, Up Next and recent
  movies/shows. Catalog browsing is paged, and search, favorite/watched actions,
  skip-intro/credits controls, and permitted Jellyfin downloads are available.
  Downloaded files use Android's background DownloadManager and have their own
  Downloads destination (queued, downloading, ready, failed), which works with
  no sign-in or network; text subtitles and a poster are saved with them, and
  positions watched offline sync to the account that downloaded them. Artwork
  is requested from Jellyfin using the signed-in session. A compact dock shows the retained title and playhead while browsing;
  opening its Player action reattaches the decoder surface before playback can
  resume. Catalog pages load 40 titles at a time, one query per type.
- `app/src/main/java/com/illixion/convolution/data/` is the typed data layer:
  `LibraryStore` / `LibraryViewModel` (sign-in, lists, series, collections,
  search, downloads, settings) and `NowPlaying` publish immutable `StateFlow`
  snapshots; the screens only read them and send requests.
- Playback is planned from what the headset's decoders report: the file itself
  when it can be decoded, else a lossless remux, else the narrowest server
  transcode, with the reason in the plan. A track that can't be decoded is
  converted and announced, never dropped silently; a playback error leaves the
  player open with Try again / Convert on server / Close.
- The library activity uses Meta VR Layout SDK's `SpatialScene`. Side panels
  (adjustments, track and quality pickers) are opaque secondary windows when
  supported, and draw over the page otherwise. Preferences are persisted by the
  data layer, but only some are offered by the current screens.
- Strings are one file per screen owner in `app/strings/`; the generator checks
  each file's key prefix and rejects duplicates.
- Compose owns the library and shared transport UI. An app-scoped Java
  `PlaybackSession` owns Media3 / MediaCodec, soundtrack audio, subtitles and
  watch reports, and can change server stream (quality, audio, burned subtitle)
  without moving the playhead. Activities borrow surfaces; switching presentation preserves
  position, pause intent, subtitle track and the reporting session. Playback
  pauses while detached. This is not a background-playback service, and state
  does not survive process termination.
- `HomePlayerActivity` is an ordinary Horizon Home window. Flat video uses a
  SurfaceView; packed stereo uses OS 207's stereo composition API when available.
  Older OS versions route stereo into the spatial presentation.
- `SpatialPlayerActivity` uses Spatial SDK 0.14, passthrough, a movable video panel,
  a movable Compose control panel and a caption panel parented to the
  picture. Video uses `VideoSurfacePanelRegistration` for direct decoder output.
  Controls and captions use compositor layers at 320 dpi; captions have a dark
  backing and do not intercept pointer hits. Initial placement uses the first
  valid head pose, with the picture centred 15 cm above eye height. Controls
  follow a dragged picture and can also be moved independently. Direct-surface
  interaction components are bound after the panel SceneObject is created.
  The scene publishes listener and screen poses in a shared SDK reference space
  through `SpatialPoseSink`, the boundary for a future object-audio renderer.
  No object audio is rendered yet. Home-window pose access remains unresolved.
- The retained C++ `PlayerActivity` is the first milestone's OpenXR presentation,
  available through the DEBUG fixture's `presentation: "native"` setting.
  Its decoder writes directly to `XR_KHR_android_surface_swapchain`. No video
  texture is drawn into an eye buffer. Packed SBS/OU content uses one cropped
  quad per eye. Captions use a transparent surface slightly nearer the viewer.

## Receive settings from another Convolution

On Quest, open **Settings → Device Setup**. With both devices on the same
local network, scan the Quest's QR code with the iPhone or iPad Camera, or
use **Settings → Device Setup → Scan a Photo of the Code** in Convolution
on the sending device. The code can be scanned from a headset cast or a
captured image. Select Stash and any signed-in Jellyfin account you want to
send, then confirm. Clear Nextcloud and Jellyfin entries that contain only
a server API key, which this port cannot import.

Quest receives the existing RAVEDeviceSetup v1 transfer over Bonjour with
an ephemeral X25519 HPKE key and an authenticated reply. The QR expires
after three minutes or when the screen closes. The imported accounts are
saved in Android Keystore-backed storage and applied without re-entering
a password or key. The Jellyfin sign-out action removes its saved token.
Quest download metadata and pending watch progress are tied to a Jellyfin
server and user. Older downloads without ownership are excluded.

## Build

### AI 3D for Stash photos

Open a photo and select **AI 3D** on Horizon SDK 207 or newer. The first use
offers the official Depth Anything V2 Small weights (Apache-2.0, about 100 MB,
pinned by revision and SHA-256, from Hugging Face; we host no model files). The
headset builds its model files from them (`Quest/depth`: a skeleton in the APK
per input size plus the weights, checked against the exporter's checksum), runs a
self-test on the GPU through LiteRT, and uses the CPU instead if the GPU fails
it. The input size follows the picture's shape (518×294, 686×518 or 518×686,
letterboxed). Photos never leave the headset. A photo stays in 2D while depth is
prepared and, with the reason beside the control, when it can't be: there is no
stand-in depth. `docs/plans/quest-ai-3d.md` has the measurements, the design and
the API screens use.

### Toolchain

Install matching **open-source Swift 6.3.3** and its Android Swift SDK. Apple's
Xcode toolchain cannot cross-compile this target. Follow the official
[Swift Android setup](https://www.swift.org/documentation/articles/swift-sdk-for-android-getting-started.html),
including the SDK's `setup-android-sdk.sh` step with the NDK selected below.

Required Android tools: SDK 36, NDK `27.0.12077973`, CMake `3.22.1`, and JDK 21.
The Gradle wrapper selects 8.13; AGP is 8.11.1 and Kotlin/Compose compiler 2.1.0.
The Android 14 minimum follows Spatial SDK; stereo Home windows additionally
require Meta VR OS SDK 207. JSDK stubs are compile-only and never packaged.
Python 3 packages the native runtime dependency closure.

```sh
# Only needed when they aren't in the default places (build-core.sh's header):
# export SWIFT_ANDROID_BIN=/path/to/swift-6.3.3/usr/bin/swift
# export SWIFT_ANDROID_BUNDLE=/path/to/swift-6.3.3-RELEASE_android.artifactbundle
# export ANDROID_NDK_HOME=/path/to/ndk/27.0.12077973
export ANDROID_HOME="$HOME/Library/Android/sdk"
export JAVA_HOME=/Library/Java/JavaVirtualMachines/temurin-21.jdk/Contents/Home
./Quest/build-core.sh
./Quest/gradlew -p Quest :app:assembleDebug
```

If `build-core.sh` crashes compiling RAVESDK's `Package.swift` (`unknown argument:
'-target-arch-variant'`, signal 11), the open-source 6.3.3 toolchain is reading a
newer Xcode's macOS SDK. Point it at an older SDK for that run, for example
`SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ./Quest/build-core.sh`
(found 2026-11-07 with Xcode's macOS 27.2 SDK).

Off-device tests:

```sh
./Quest/gradlew -p Quest :app:testDebugUnitTest   # JVM: coordinator rules, pairing links, paired-channel keys
./Quest/native-tests/run.sh                        # desktop C/C++: VGAT reader, chunk store, pairing maths
python3 Quest/app/test_generate_string_resources.py # string-file rules
```

`native-tests/run.sh <track.vgat>` also prints a real track's first-pair sums for
comparison with `swift run --package-path Quest/native-tests/fixtures/swift MakeFixtures --sums <track.vgat>`.
The fixtures include tracks the Mac worker wrote for the 2D-flow, depth and gain
workloads, checked against what VergenceCore reads in them (`fixtures/README.md`).
The paired-channel test talks TLS-PSK to a real coordinator when
`VERGENCE_PAIRED_TEST=host:port`, `VERGENCE_PAIRED_DEVICE` and
`VERGENCE_PAIRED_TOKEN_FILE` name one (a throwaway `vergenced` with that device
in its `devices.json`); otherwise it is skipped.

The default RAVESDK path is `../../RAVESDK` relative to `Quest/`, matching the
Apple worktree layout. Override with `RAVE_SDK_PATH` if needed. The build creates
an arm64-only SDK descriptor to avoid SwiftPM 6.3.3 selecting armv7 resources
from the multi-architecture SDK. Generated SDK files, libraries and APKs are
ignored by Git.

The Quest implementation is integrated into Hypnos and RAVESDK `main` as of
2026-10-08. Build against the matching sibling RAVESDK checkout containing
`RAVEMediaCore` and `RAVEQuestCore`; the original work branches are historical.

## Smooth Motion and AI HDR from an analysis computer

Library titles get in-between frames at the headset's display rate from fields a
Vergence analysis coordinator prepares on another machine
(the Vergence desktop app on a Mac or PC, or `vergenced` on a server;
`docs/plans/analysis-workers.md`). The Quest runs no network; it only warps and
blends.

- **Settings → Analysis computer** pairs with the coordinator by RAVECompanion's
  six-digit comparison (Find computers over NSD, `_vergence-pair._tcp`; or an
  address or `vergence://pair` link typed in), or takes an HTTP address and a
  `play` token as the Vision Pro does. The pairing token is sealed with an
  Android Keystore key (`SecureStore`); the pairing maths is Controller Bridge's
  C (`cpp/third_party/controller-bridge`, vendored, see `VENDORED.md`).
- A paired Quest reaches the coordinator over its paired channel: TLS 1.2 PSK on
  port 8421 (`PairedChannel.kt`, Bouncy Castle), HTTP/1.1 inside, no bearer token.
  A typed-in server uses plain HTTP with `Authorization: Bearer`.
- What a title asks for, as the Vision Pro does: a packed 3D title
  `smooth-motion-3d` (the left eye's flow, each frame's disparity), a 2D title
  `smooth-motion-2d` (the whole picture's flow, the same pass in its mono form)
  and, when the display reports HDR, `ai-hdr` (a 16×9×8 gain grid per frame).
  Each workload reports its playhead as a player of its own. There is no AI 3D
  presentation on Quest yet, so `ai-3d-depth` isn't asked for; its mesh warp
  (`DepthWarpPass.kt`, `depth_warp.*`, the port of Vergence's `StereoMeshWarp`)
  and the depth lookup are built and tested for when there is.
- `PlaybackSession` asks the coordinator once per title (`POST /v1/playing`),
  reports the playhead every 5 s and at once after a seek, and reads 10 s chunks
  around the playhead, partial ones again every 1.5 s (`AnalysisWindow.kt`, the
  Vision Pro's rules). The chunks are parsed and looked up in C++
  (`cpp/analysis/analysis_track.*`, `libconvolution_analysis.so`).
- With a track, the decoder writes into `SmoothMotionRenderer`'s SurfaceTexture
  instead of the presentation's surface. A GLES 3 thread copies each frame, and on
  every vsync draws either the real frame or the shared-field pass
  (`assets/smooth-motion/shared_field.frag`, the port of Vergence's Metal
  `SharedFieldInterpolator`) into the Home SurfaceView or the Spatial SDK panel.
  Frames without fields yet, HLS transcodes and spatial videos play as before.
- AI HDR (`gain_mean.frag`, `gain_apply.frag`, the port of Vergence's
  `GainGridPass`) draws the frame into a target, reduces its gain to a mean
  through a 64×32 mip chain, scales log gains to hold that mean at 2.5× (the
  cap), ramps in over a second after opening or a seek, and writes BT.2020 PQ
  into a 10-bit window surface (`EGL_EXT_gl_colorspace_bt2020_pq`). Without such
  a surface, or on a display that isn't HDR, it stays off.
- Logcat: `adb logcat -s ConvolutionAnalysis ConvolutionPairing ConvolutionSmooth`.
  Every 5 s the renderer logs how many refreshes were interpolated, the draw's
  CPU time and the pass's GPU time (`GL_EXT_disjoint_timer_query`).

None of this has run on a headset yet (2026-11-07): the pairing UI, the
renderer in both presentations and its frame time are open device checks.

## Object-audio spike (debug builds)

`docs/plans/quest-av-fidelity.md` §4.3. A debug-only activity
(`app/src/debug/`, no UI) plays the first 60 s of the dev Jellyfin's demo clip
in a loop on a fixed screen: the video at full resolution, its objects rendered
binaurally (Steam Audio over one AAudio callback) as ExoPlayer's clock, and a
GPU load standing in for AI 3D. A release APK has none of it.

```sh
./Quest/objectaudio/fetch-deps.sh        # Steam Audio, libFLAC, libopus into Quest/downloads/ (ignored)
./Quest/build-core.sh && ./Quest/gradlew -p Quest :app:assembleDebug
scripts/dev-jellyfin.sh up
./Quest/native-tests/objectaudio/run.sh  # criteria 1-3 on the desktop
./Quest/objectaudio/measure.py -s <serial>   # criteria 4, 5 and 7 on the headset
```

`measure.py` runs 30 minutes with 64 sources (32 on Quest 2), then 5 minutes
each with 128 sources and with Opus bundles, and writes
`Quest/build/objaudio-reports/<time>-<model>/report.md`. Wear the headset, or
pass `--keep-awake`; `--unplugged` for a battery figure that means something.
The demo has 11 objects, so larger counts render copies of them turned around
the listener, each decoded again. Without `fetch-deps.sh` the debug APK builds
without the engine and the spike reports that.

`native-tests/objectaudio/placement.golden` is written by the Apple app's own
code (`goldens/`, `swift run MakePlacementGoldens > ../placement.golden`).

## Run in Meta Spatial Simulator

On Apple silicon, the [Meta VR CLI](https://developers.meta.com/vr/essentials/metavr-install/)
can run the standard Home activities from the existing Quest APK. Install
the Android Emulator and SDK platform-tools, then run:

```sh
metavr tools install spatialsim
metavr ssim start --no-device-auth
metavr ssim status
# Replace emulator-5554 with the simulator serial shown by the status command.
metavr -d emulator-5554 app install Quest/app/build/outputs/apk/debug/app-debug.apk
adb -s emulator-5554 reverse tcp:9998 tcp:9998
adb -s emulator-5554 reverse tcp:8097 tcp:8097
metavr -d emulator-5554 app launch com.illixion.convolution.quest
metavr -d emulator-5554 capture screenshot -o build/quest-home.png
```

Start the disposable Stash and Jellyfin services first when testing browse or
playback. Use `metavr ui wait` and `ui tap` for visible controls. The DEBUG APK
exposes Stash photo item, viewer position and slideshow toggle tags as resource
IDs. The Settings child window may require screenshot-guided coordinates.
Meta Spatial Simulator runs the Home UI, including flat video. The immersive
player opens the simulator's unsupported screen and requires headset testing.

## Run on USB

Enable developer mode and USB debugging on a Quest 2 or Quest 3, connect it,
and accept the ADB authorization prompt in the headset.

```sh
adb devices
adb install -r Quest/app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.illixion.convolution.quest/com.illixion.convolution.MainActivity
```

Open Convolution from Unknown Sources if the launcher panel is not visible.
Sign in to Jellyfin or receive a sign-in through Device Setup, then choose a
title, quality and subtitle track. Quest saves the access token with Android
Keystore-backed storage for the next launch. The debug fixture's disposable
sign-in stays in the app session. The app allows HTTP for local development
servers.

Home and spatial modes use the same Play/Pause, ±10s and scrub controls. **Spatial
view** enters the passthrough scene. **Window** returns through Horizon Home;
it is unavailable for stereo on OS versions below 207. Library returns to the
Compose catalog, whose Resume button reuses the retained session.

The following controller shortcuts apply to the retained native presentation:

| Controller input | Action |
| --- | --- |
| A | Pause / play (restart after the end) |
| B | Return to the library |
| X | Recenter the screen in front of the current head pose |
| Right stick left/right | Seek backward/forward 10 seconds |

For the disposable local Jellyfin, start `scripts/dev-jellyfin.sh up` and use
`adb reverse tcp:8097 tcp:8097`. The headset can then reach
`http://127.0.0.1:8097`. Never use a real Stash server for development checks.

A DEBUG-only `files/dev-launch.json` can automate local sign-in and one title.
Fields: `server`, `username`, `password`, `playName`, optional `startOver` and
`subtitleLanguage`, and `presentation` (`spatial`, `native`, or default Home).
Push a file to `/data/local/tmp/` and copy it with
`adb shell run-as com.illixion.convolution.quest cp ... files/dev-launch.json`.
It is consumed and deleted at startup. Keep fixtures out of Git and avoid
putting credentials or access tokens in shell arguments or logs.

## Validation and limits

The first milestone's native presentation on Quest 3 has loaded the Swift library, authenticated to the disposable Jellyfin,
listed 15 titles, and decoded the 3840×2160 HEVC demo with sound. Hardware decoder
initialization measured 54–84 ms; the first frame arrived about one second after
the compositor surface was created. The user confirmed pause and seeking.
The user also confirmed upright, readable orientation after enabling Meta's
image-layout extension and requesting OpenXR 1.0.34 (the initial 1.0.0 path
mirrored the picture). These are startup observations, not sustained playback or picture-quality
benchmarks. Some dropped frames were reported during seeks.

Apple visionOS, iOS, tvOS and macOS builds also pass with the shared code split.
The generated half-SBS clip decoded and seven French subtitle cues were fetched
and parsed on Quest 3. The user confirmed correct picture/caption proportions
after avoiding a duplicate SAR correction on half-packed content. Packed eye
crops inset one pixel to avoid compositor filtering across their boundaries;
the user confirmed this removed a cyan line at the picture's left edge.
Quest 2 has not been checked. Use `adb logcat -s ConvolutionCore ConvolutionMedia
ConvolutionXR` for code-defined telemetry. Recent Horizon OS versions prevent
scrcpy from providing useful app screenshots; headset observation is required.

The hybrid app builds and runs on Quest 3 after its update to OS SDK 207. The user
confirmed Home-window HEVC picture, sound and controls while Home remained
visible, then confirmed correct SBS proportions, stereo and French captions.
Spatial passthrough video also runs, and telemetry confirms listener/screen
pose updates. The first spatial controls/captions were blurry; compositor
layers and increased pixel density improved them, though the user still described
some softness. The user confirmed picture dragging, caption backgrounds,
normal-sized controls below the picture, and Window → Spatial mode changes
preserving the paused playhead. Telemetry also records video grab transitions.
The retained native presentation was not visually rechecked after this refactor.

The new Quest library and secondary-window code build successfully. On Quest 3
OS SDK 207, the Layout SDK reports spatial-window support and the disposable
Jellyfin login returns 15 catalog entries. The user confirmed the library layout,
readable text after the theme foreground fix, and Settings appearing as a
separate movable Home window. The compact dock pauses from the library and
reopens the player with its picture surface attached.

The 2026-12-22 data-layer, planner and download changes are covered by JVM and
Swift tests only; none of them has been tried on a headset.

Still outside this slice: dedicated series/season and collection screens,
film-package downloads, object audio / Opus rendering, MVC discs, separate confirmation of controller versus hand input, rich subtitle
styling and adjustable stereo subtitle depth,
HDR tone-mapping validation, and depth-based 2D→3D. No comparison against
Bigscreen's sampling path or other players has been established.
