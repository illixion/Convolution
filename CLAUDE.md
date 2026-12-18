# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Hypnos is a visionOS app for Apple Vision Pro that displays images and videos with 2D to 3D spatial photo conversion. It integrates with [Stash](https://stashapp.cc/) media server via GraphQL API, supports local files, and can receive media via the system share sheet.

## Names

**Convolution** is the shipping, user-facing name (decided 2026-10-03; the App Store Connect
reservation is still pending). **Hypnos** is the internal codename and stays in code: the Xcode
project/scheme/folders, `Hypnos*` types, the `com.illixion.hypnos` bundle id and the `hypnos://` URL
scheme. User-visible strings (display name, permission prompts, in-app copy, README, the Jellyfin
plugin's display name) say Convolution. Never put "Dolby"/"Atmos" in user-facing text — say "object
audio".

## Workflow

Always create a git commit at the end of a task, without waiting for the user to ask. Group related changes into a single commit; keep the commit message focused on the "why".

## Quest / Horizon OS handoff

The development Android port lives in `Quest/` and is part of this repository,
not a separate app/backend fork. Read `Quest/README.md` for build/deploy commands,
`docs/plans/quest-parity-roadmap.md` for the architecture review and ordered work,
and `.claude/rules/hypnos-quest-port.md` before modifying the port.

Compose/VR Layout SDK owns Home windows; Spatial SDK owns the optional movable
passthrough player. One `PlaybackSession` owns Media3/MediaCodec and lends
surfaces to presentations. Portable Swift is in RAVESDK's `RAVEMediaCore` and
`RAVEQuestCore`; important backend behavior must converge there, with Android
and Apple framework bindings kept outside it. Never reset the playhead when
changing presentation, quality, decoder or server stream identity.

The Quest implementation and reviewed roadmap are merged into the primary
Hypnos and RAVESDK repos as of 2026-10-08. Start new work from their current
`main` branches; the older `quest-player` / `wt/Hypnos-quest-player` branches
are historical integration work. Use `apple-worktree` for any new worktree.

**Next work is roadmap steps 1 and 2, not object audio:** fix unscoped offline
ownership/sync, chapter skip boundaries and stream/job reporting identity,
then converge the duplicated Jellyfin DTO/planner code and introduce typed
Android state. These are documented open findings, not fixed by the merge.
Quest 3 previously confirmed Home/spatial picture, captions, geometry, pause
handoff and the browsing dock. The newer paging/watch/download features have
build/install evidence but still need headset interaction checks. Quest 2,
object audio, MVC discs and fake-3D are not validated implementations.

## Build Commands

Check every platform with `scripts/check-all-platforms.sh` (visionOS, iOS, tvOS, macOS through Apparition's
`build-and-sign --no-deploy --platforms`: the platforms build at the same time, as real signed builds, kept and reused
by the next install of the same sources; `--rebuild` forces a compile). **Never write a `for` loop over `--platform`**:
pass `--platforms A,B,...` (or the script). Name platforms to build fewer: `scripts/check-all-platforms.sh iOS tvOS`.
The sideload-only flag variants below go through the same script, after `--`:
`scripts/check-all-platforms.sh -- --set YOUTUBE_CONDITION=HYPNOS_YOUTUBE` (the flag names are in the bullets below).
The raw `xcodebuild`, only when Apparition is not installed:
```bash
xcodebuild -quiet -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'generic/platform=visionOS' build CODE_SIGNING_ALLOWED=NO
```

## iOS / iPadOS

The same target builds for iOS 26 (`SUPPORTED_PLATFORMS` covers iphoneos,
iphonesimulator, xros, xrsimulator; device family 1,2,7). Compile check:

```bash
xcodebuild -quiet -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

**Always compile both platforms before committing** — a visionOS-only API is
an iOS build break and vice versa.

Shared code must never read SwiftUI's raw `openWindow`/`pushWindow`/`dismissWindow` environment actions: use the
`@OpenWindowProxy` / `@PushWindowProxy` / `@DismissWindowProxy` wrappers from `Support/WindowActions.swift`, or it will
not compile on iOS. The rest of the port (window router, `PlatformShims`, capability flags, the ornament-scroll gotcha)
is in `.claude/rules/hypnos-ios-port.md` (auto-loads when touching `Views/IOS/`, `PlatformShims.swift`,
`WindowActions.swift` or `IOSWindowRouter.swift`).

## tvOS

The same target builds for tvOS 26.2+ (`SUPPORTED_PLATFORMS` adds appletvos,
appletvsimulator; device family adds `3`, alongside iOS/iPadOS's `1,2,7`).
Compile check:

```bash
xcodebuild -quiet -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'generic/platform=tvOS Simulator' \
  -derivedDataPath build/dd-tv build CODE_SIGNING_ALLOWED=NO
```

(The old `-target … -sdk appletvos` form fails with `Unable to resolve module dependency: 'DebugLog'`:
it can't resolve the package products. Use the scheme. Delete `build/dd-tv` afterwards.)

**Always compile all three platforms before committing.** tvOS is the
strictest of the three SDKs here — several APIs the iOS build happily links
are unavailable on tvOS, and the whole shared module (views the tvOS UI
never presents included) has to compile as one target.

The tvOS-specific root UI (`Views/TV/`), the all-platform auth bug tvOS
testing surfaced, the capability-flag/`#if !os(tvOS)` fencing, known gaps,
the tvOS icon format, and the disposable Jellyfin dev instance + Library
feature seed data are all documented in
`.claude/rules/hypnos-tvos-port.md` (auto-loads when touching `Views/TV/`,
`TVTab.swift`, `TVLab/`, `JellyfinPlugin/`, or `scripts/dev-jellyfin.sh`).

## macOS

Native SwiftUI on macOS 26 (`SUPPORTED_PLATFORMS` adds `macosx`,
`MACOSX_DEPLOYMENT_TARGET = 26.0`) — not Catalyst, not Designed-for-iPad.
Compile check:

```bash
xcodebuild -quiet -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'generic/platform=macOS' build CODE_SIGNING_ALLOWED=NO
```

Sandboxed (`Hypnos/Hypnos.entitlements`, wired only for macOS via
`"CODE_SIGN_ENTITLEMENTS[sdk=macosx*]"` — iOS/tvOS/visionOS still ship with no
entitlements file at all): `app-sandbox`, `network.client` (Stash/Nextcloud),
`files.user-selected.read-write` (Settings → Backup's `fileExporter`/
`fileImporter`, which — unlike tvOS — already works unmodified on macOS under
sandbox with this entitlement). The app icon's `AppIcon.appiconset` gained a
`mac` idiom (16→512pt, 1x/2x) alongside the existing iOS `universal` entry,
generated from the same flattened 1024×1024 source as the other platforms —
square, no rounded-square mask baked in (a cosmetic gap, same spirit as
tvOS's "no per-layer parallax art was made").

The Mac runs the same UI as visionOS and iOS (since 2026-10-25): `ContentView`'s
tabs as a sidebar, and a real window per picture, video, slideshow and shared
file with the shared `PhotoWindowView`/`VideoWindowView`/`RemoteViewerWindowView`.
How (the scene list, `Support/MacViewerWindow.swift`, the Metal and WebKit
views as `NSViewRepresentable`s, the menu bar, the UIKit-gap seam files), what
a Mac can't have (3D, immersive spaces), and how to drive the Mac build
without clicking are in `.claude/rules/hypnos-macos-port.md` (auto-loads when
touching `Views/Mac/`, `Mac*.swift`, `HypnosCommands.swift`,
`PlatformImage.swift` or `PlatformPasteboard.swift`).

## UI Tests (XCUITest)

```bash
./scripts/run-ui-tests.sh                                   # whole suite, ~3.5 min
./scripts/run-ui-tests.sh WelcomeFlowUITests                # one class
./scripts/run-ui-tests.sh WelcomeFlowUITests/testSkipDismissesTheFlowAndLandsInTheApp
```

`HypnosUITests` is the app's only test target (XCUITest is the only way to drive a visionOS app's UI). Always run it
through the script, which keeps `-collect-test-diagnostics never` (a passing run otherwise hangs 600 s). How the suite
is wired (shared accessibility identifiers, `-UITestDefault` launch arguments, `AppLauncher.baseline`, device-only
Spatial 3D) is in `.claude/rules/hypnos-ui-tests.md` (auto-loads when touching `HypnosUITests/`).

## Architecture

### App Structure
- **HypnosApp.swift** - App entry point defining scenes: main window, photo-detail pop-out, video-detail, shared-photo viewer (shared *videos* reuse video-detail), console, GPU memory monitor, remote-viewer (slideshows; the id predates the rename), and the immersive spaces: Spatial3DImmersiveSpace and the players' CinemaSpace (`Views/Cinema/`: big screen and head-locked sound for the film player and video windows), all `immersiveEnvironmentBehavior(.coexist)` so a system environment stays up. The wearer has a remote on the forearm in the immersive spaces: `Views/Sleeve/ForearmSleeve.swift` is the one driver (one hand-tracking ARKit session, `NSHandsTrackingUsageDescription`; the switch and arm in Sound and Picture's Cinema section; attach / detach to whichever space is open; a head-pose source), worn through RAVEEngine's `RAVESleeveWearer` (RAVEPanel, linked for visionOS only), and what's on the arm is a `SleeveRemote`: `Views/Cinema/CinemaRemote.swift` (`RAVESleevePresets.mediaRemote`, wired to whichever player owns the cinema, in the HUD and Big Screen, plus Recenter and Window) or `Views/Pictures/PhotoSleeveRemote.swift` (the photo viewer HUD, through RAVEUI's HUD space hooks). Debug: `sleeve`, `setSleeve`, `sleevePress`
- **HypnosAppIntents.swift** - App-target glue for `RAVEOpenMainWindowIntent` (RAVEUI): the `AppIntentsPackage` chain plus the Siri/Shortcuts phrases ("Open a Hypnos window"). Exists because a visionOS icon tap with any window alive summons the nearest window to the user (dragging pinned windows out of their rooms) with no public opt-out — the intent is the supported way to always get a fresh main window at your location. The window-session registry itself is RAVEUI's `RAVEWindowSessionRegistry` (the local `WindowSessionRegistry` was deleted). The type window values persist their size as is likewise RAVEUI's now, `RAVECodableSize` — same property names as the deleted local `CodableSize`, so existing scene-restoration archives still decode.
- **AppModel.swift** - Central `@Observable` state container for gallery data, server config, filter state, video playback state, memory monitoring, and persisted settings (UserDefaults)
- **PhotoWindowModel.swift** - Per-window `@Observable` model for individual photo viewers. Contains all stored properties, init/start lifecycle, core image loading pipeline, interaction tracking, shared utilities, and resource cleanup. Split into extension files by concern:
  - **PhotoWindowModel+VisualAdjustments.swift** - Auto-enhance (3-tier cache), brightness/contrast/saturation adjustments, 3D adjustment preview with debounced reload
  - **PhotoWindowModel+Spatial3D.swift** - 3D mode activation/deactivation, `ImagePresentationComponent` creation, spatial 3D generation, viewing mode switching, resolution override
  - **PhotoWindowModel+BackgroundRemoval.swift** - Background removal pipeline: toggle, full-resolution processing, cache loading, resolution reloading, state management
  - **PhotoWindowModel+MemoryManagement.swift** - Idle downscale (release/thumbnail/restore), scene phase tracking, lightweight display transition
  - **PhotoWindowModel+GalleryNavigation.swift** - Gallery image switching, prev/next navigation, lazy loading pagination, rating/activity counter updates
  - **PhotoWindowModel+UIControls.swift** - Share sheet, UI auto-hide timers, image flip
  - **PhotoWindowModel+AIDepth.swift** - AI 3D: the depth-mesh viewing mode (RAVEMedia's `RAVEAIDepthPhotoView`), its source picture and depth map, and how it yields to the other modes

### Windows Tab (window manager)
`WindowsTabView` is the app's window inventory: every open window with **Summon** and **Close** on each, plus Hide All / Close All underneath. The registry, the rows and the recycle mechanics are **RAVEUI's** `RAVEWindowRegistry` / `RAVEWindowManagerView`; the app supplies only labels and fresh-identity clones, in `Model/ManagedWindows.swift`, applied to each scene root in `HypnosApp` via `.manageWindow(...)`.

**Summon is a recycle, not a recall** — it dismisses the scene and opens an equivalent fresh one. That serves the ordinary case (fetch a window snapped in another room) *and* the visionOS 27 regression where a summoned scene is activated but never re-attached to a compositor placement, leaving the window permanently invisible while the scene still reports itself active and visible (`internal_docs/visionos27-invisible-window-feedback.md`; reproduces with stock Clock). Nothing app-side redraws such a scene, so destroying it is the only recovery — and `openWindow` against the live scene is the call that *causes* it, which is why the same dismiss-then-reopen shape already guards the cross-room summon in `ContentView.handleRemoteViewerOpenIfNeeded` / `handlePhotoWindowOpenIfNeeded`.

The `recreated()` clones on `PhotoWindowValue` / `VideoWindowValue` / `RemoteViewerWindowValue` / `RemoteAlertWindowValue` carry the same content under a **new window id**, which is what lets the dismiss and the open be issued in the same turn without the fresh window matching the dying scene. `SharedMediaItem` has no separable identity, so its window reopens verbatim after waiting for teardown. Recreated windows drop `wasPushed` — there is no originating gallery window left to pop back to.

Main windows are managed too, so a second Gallery window parked in another room is recoverable; each Windows tab excludes the window it is displayed in (RAVEUI's `raveWindowToken` environment value). Close All goes underneath SwiftUI to UIKit scene sessions (`RAVEWindowScenes.destroyAll(except:)`) because a window that never got a layout pass never registered — which is exactly the launch-time variant of the same bug.

### Data Flow
Four library sources, chosen via `AppModel.librarySource` (`LibrarySource`: `.photos`/`.stash`/`.local`/`.nextcloud`) and resolved to the pair actually in force by `AppModel.effectiveLibrarySource`/`makeSources(for:apiClient:)`:
1. **PhotosImageSource/PhotosVideoSource** - The device photo library, via `PhotosIndexStore`. The default with no server configured, and always available — no setup needed.
2. **GraphQLImageSource/GraphQLVideoSource** - Fetches from a Stash server via `StashAPIClient`. Selectable once `stashServerURL` is set.
3. **LocalImageSource/LocalVideoSource** - Scans `Documents/Photos`/`Documents/Videos` for local files. Always available too, like Photos — needs no permission and no setup, so unlike Stash there's nothing to gate it behind. Settings → Local Files is informational only (where to put the files), not a toggle.
4. **Nextcloud** (`NextcloudMedia`, the in-repo package under `Packages/`) - A Nextcloud server's files under a chosen root folder, listed over WebDAV and signed in through Login Flow v2 so the app never sees the password. Selectable once `hasNextcloudServer`. Photos taken from a scan rather than an upload carry no server-side dimensions, which is what `MediaAspectStore` and the original-aspect grid's "Sources that report no dimensions" note below are about.

**Jellyfin is not a `LibrarySource`.** It feeds the separate **Library** tab and the film player through the server-agnostic `MediaServerLibrary` (`Services/Library/`), not the Pictures/Videos pipeline.

`AppModel.availableLibrarySources` is which of the four currently apply — Photos and Local unconditionally, Stash and Nextcloud once configured; `effectiveLibrarySource` falls back to Photos when the stored choice isn't one of them (server removed). The tab bar's library-switch button (`TabBarOrnament`, only shown on Pictures/Videos with more than one source available — which, with Local always in the list, means Pictures/Videos always) is a dropdown menu rather than a cycling button, since more than two sources made "tap to switch to the other one" ambiguous about where a tap would land.

Source protocols:
- `ImageSource` - Protocol for paginated image fetching with optional filter support
- `VideoSource` - Protocol for paginated video fetching

### Tab Navigation
Tabs defined in `Tab.swift`: Pictures, Videos, Albums, Library (Jellyfin), Now Playing, Filters, Windows (visionOS only), Settings. Tab switching managed by `ContentView` with ornament-based navigation via `TabBarOrnament`. The developer Console is a page under Settings → Developer (since 2026-12-15; the `.console` case stays for restored windows, never in the tab bar). **Now Playing** (`Views/Playback/NowPlayingHubView.swift`, every platform, tvOS too) lists what plays on this device (`LocalPlaybackRegistry`, which every video and film player feeds through `PlayerHandoff`'s transport, and the music session) and on each paired Convolution, with play/pause, ±10 s, a scrubber, Stop and Play on This Device; sending a title to a paired device (`PeerDeviceManager.transfer`: pause, send at the paused playhead, close the sender) switches the sender to it. `scripts/peer-remote-harness.py` checks handoff and remote control between a tvOS and an iOS simulator against the dev Jellyfin. **Filters is always there** and has two halves (a segmented switch, `filters.mode`): *Filters* (the Stash / Photos criteria for the grids; only offered while the library has something to filter by, `LibrarySource.offersFilters`) and **On This Device** (`Views/Filters/OfflineBrowserView.swift`): one grid of everything that opens without a network, from any source, with type chips (Pictures, Videos, Films & Shows, 3D Models), search and sort. In Local or Nextcloud, where there are no filters, the tab is only the on-device browser. `Services/Offline/OfflineCatalog.swift` builds the list: Documents/Photos and Documents/Videos files (the Library's `Videos/Jellyfin` downloads are Films & Shows, not Videos), Library downloads (`LibraryOfflineStore`), generated 3D models (`Gen3DLibrary`, sideload visionOS only) and **server pictures whose full size is in `DiskImageCache`**. The disk cache keeps only a hash of the URL, so a picture is *recorded* (`OfflineCatalog.notePicture`, from `PhotoWindowModel.loadDisplayImage`) when the viewer has its full size; pictures cached before 2026-11-19 are not listed until opened again, and a record whose file the cache evicted is dropped on the next reload. Opening an item goes through the same paths as the grids (photo / video windows, `LibraryPlayback`, the Gen3D volume). Not included: the Photos library (it is the device's own, with its own source) and music downloads (not wired yet).

Past a separator at the **end of the tab bar**, `TabBarOrnament` shows a **play button** that starts a slideshow of what the current tab is showing (Pictures/Videos with the filter in force). It's absent on other tabs, and on Pictures/Videos until content has loaded. This is the supported way to get "slideshow of what I'm looking at"; see `.claude/rules/hypnos-slideshows.md`. There used to be a Local tab with its own ornament-level slideshow case; Local is a library source now (see Data Flow above), and its folder browser (`LocalFolderBrowserView`, under Albums) offers its own per-folder "Play Slideshow" control in context instead.

### Albums Tab
`AlbumsTabView` browses whichever library is in force. For Photos and Stash, a container (`MediaContainer` — a Photos album/smart album, a Stash gallery, or for video a Stash group) is a single filter value: opening one calls `AppModel.applyContainer(_:isVideo:)`, which sets the matching field on `currentFilter`/`currentVideoFilter` and switches to Pictures/Videos, so there's no second content pipeline — paging, sort, and the rest of the filter are all the one the grids already use. `AppliedContainerBanner` is the way back, reading the applied filter rather than separate state so it can't disagree with the grid it's captioning.

Local doesn't fit that shape — a folder nests, and a `MediaContainer` is one filter value applied once, not a place to descend into and climb back out of — so `LocalFolderBrowserView` renders instead of the container grid whenever `appModel.effectiveLibrarySource == .local`: real up/down navigation over `Documents/Photos` or `Documents/Videos` (whichever `isVideo` — the same flag Photos/Stash use to split image vs. video containers — picks), with a folder tree state (`MainWindowModel.localFolderPath`, `.albumsReselected` for "pop to root" on a re-tap) that outlives tab switches for the same reason `albumsShowingVideos` does. Tapping a file opens it directly (no filter/apply step, since a folder's contents aren't a filter criterion); a per-folder "Play Slideshow" button covers what the ornament's slideshow button used to do for the old Local tab.

### Area guides (path-scoped rules)

The per-subsystem design notes, and the device findings behind them, live in `.claude/rules/`. Each file loads
automatically when you read or edit a file it covers (the globs are in its frontmatter); open it directly when you start
work on an area without having touched one of those files yet.

| Rule file | Covers |
| --- | --- |
| `hypnos-photo-viewer.md` | Photo viewer windows, `WindowResizeCoalescer`, the GPU 2D path, deep colour, auto-3D restore, Spatial 3D images |
| `hypnos-gallery-grid.md` | Pictures grid (square / justified rows), 3D depth and diorama thumbnails, thumbnail context menus and Quick Look, tvOS no-delete |
| `hypnos-video-window.md` | Video window, ornaments and control bar, WebKit / native Metal players, stream-URL strategy, the Matroska remux, visionOS player chrome |
| `hypnos-ai-3d-video.md` | AI 3D (fake-3D) engage flow, depth models and cache, `Pseudo3DSettings`, live stereo, 3D overload |
| `hypnos-film-player.md` | Object-audio film player, audio governor, Dolby Vision, picture tiers, the room |
| `hypnos-library-jellyfin.md` | Library tab, stream quality, Jellyfin 12.x, subtitles, AI Captions, On-Screen Text (burned-in subtitles + narration), offline downloads |
| `hypnos-youtube.md` | YouTube resolver chain, surround splice, quality caps, SponsorBlock |
| `hypnos-slideshows.md` | Picture and video slideshows, their profiles and window, Slideshow 3D |
| `hypnos-sleep-timer.md` | Sleep timer: what ends and in what order, player registration, Home Assistant / HomeKit accessory actions via `RAVEHome`, HomeKit signing |
| `hypnos-audio-eq.md` | Audio equalizer: one curve for every player (files, films, music, HLS streams), RAVEMedia's tap, processor and stream path, HLS audio timing |
| `hypnos-ios-port.md`, `hypnos-tvos-port.md`, `hypnos-macos-port.md`, `hypnos-quest-port.md` | One file per platform port |
| `hypnos-ui-tests.md` | XCUITest wiring |

Invariants that bite outside the files above, so they stay here:
- **Every photo-viewer geometry request goes through `WindowResizeCoalescer`.** visionOS has no window-position API, so each granted resize is also an uncorrectable move.
- **`AppModel.init` sets `RAVEMediaPolicy.depthCacheCap`.** Remove it and the depth cache never evicts.
- **Never write to `HypnosDefaults.store` from anything that runs during playback** (a progress timer, a per-report save). Any write, any key, makes every `@AppStorage` view on that store update, a ~40 ms main-thread stall measured on the Vision Pro (2026-11-09), and the flat Metal player draws on the main thread, so it drops frames. Periodic state goes to a file written off the main actor (`YouTubeWatchHistory`'s outbox is the example).
- **Apple TV is read-only for destructive changes** (decided 2026-12-03): `MutationPolicy.allowsDestructiveChanges` is false on tvOS. Any shared view or call that deletes, or rewrites shared or server data (Stash edits and counters, Jellyfin metadata and playlists, server setup, file deletes), hides itself *and* calls `MutationPolicy.require()` at the entry point. Ratings, Watched and Favorite are allowed. See `.claude/rules/hypnos-tvos-port.md`.
- **Fake-3D needs real depth.** No depth model and no cache means the flat 2D player, never a heuristic warp.
- **An App Store build never does Dolby processing itself** (decided 2026-10-10, narrowed 2026-11-01): only the OS codecs and renderers read a Dolby Vision RPU or decode TrueHD (AudioToolbox decoding AC-3/E-AC-3 for Stable Audio is the OS's codec, so it ships in every build); when a picture needs converting, the server does it. The sideload (GitHub) edition may decode TrueHD and DTS on the device with ffmpeg behind its own compilation condition (`HYPNOS_FFMPEG`), and since 2026-11-04 may also process Dolby Vision itself behind a second one (`HYPNOS_DOVI`, which needs `HYPNOS_FFMPEG`): reading and rewriting RPUs with FFmpeg (profile 7 → 8.1 in the remux) and applying them in our own shaders (3D, adjustments). Neither is ever compiled into a submission build.
- **YouTube is sideload-only (`HYPNOS_YOUTUBE`).** Nothing YouTube may compile into a submission build; build all four platforms both with and without `YOUTUBE_CONDITION=HYPNOS_YOUTUBE` before committing.
- **Private RealityKit 3D tuning is sideload-only (`HYPNOS_PRIVATE_API`).** Raw Splat 3D (the photo viewer's 3D menu: two-pass MXI rendering off, the raw gaussian splats, sharp from the side) and Settings → Developer → Spatial 3D Tuning live in `Services/PrivateSpatial3DTuning.swift`. Two levers: hidden `ImagePresentationComponent` stored properties bound by `@_silgen_name` (weak-linked and `dlsym`-checked, since the deployment target is 26.0), and CoreRE's MXI renderer overrides, which `re::Defaults` reads as `com.apple.re.<key>` from `UserDefaults.standard`; they are put in the in-memory registration domain at launch (`installAtLaunch`, before RealityKit starts), so nothing persists into a build without the flag. Key list, read sites and when each applies are in that file. Build all four platforms with and without `PRIVATE_API_CONDITION=HYPNOS_PRIVATE_API` before committing.
- **Larger depth models are sideload-only (`HYPNOS_NC_MODELS`).** Depth Anything V2 Base and Large are CC-BY-NC-4.0 (the user's decision, 2026-11-07: offer them in the sideload edition only). With `NC_MODELS_CONDITION=HYPNOS_NC_MODELS` the AI Models sheet offers them as downloads (`Services/NonCommercialDepthModels.swift`, whole-file gated) after showing the licence and "non-commercial use only"; a submission build contains no name, URL or UI of them. Build all four platforms with and without the flag before committing.
- **DTS:X object audio is sideload-only (`HYPNOS_DTSX`).** The Atmos Objects plugin decodes a DTS:X track's objects on the server with harletty, and offers that track only to a client that lists `dtsx` in `objectCodecs` (`Services/ObjectAudioEdition.swift`, sent with every `AtmosObjects/` request). A submission build never lists it, so it is never offered one; nothing DTS is compiled into the app either way. Build all four platforms with and without `DTSX_CONDITION=HYPNOS_DTSX` before committing.
- **Generated 3D is a private spike (`HYPNOS_GEN3D`).** The photo viewer's 3D menu (visionOS) can turn a picture into a wrap-around model through `Gen3DServer/` (the private image-to-3D gateway on the `ai` host; its README has the contract and the engines), shown in a volume of its own (`Views/Gen3D/`, `Services/Gen3D/`; server address and token under Settings → Developer → Generated 3D). The app talks to one engine-neutral contract, so no model or licence is tied in: engines (TRELLIS.2, Hunyuan3D 2.1) live only on the server. The flag stays empty in every submission build; build all four platforms with and without `GEN3D_CONDITION=HYPNOS_GEN3D` before committing. The GLB-to-USDZ converter (`AnythingUSDZKit`, ~5 MB, a still-unpublished sibling checkout) is linked through `Packages/Gen3DConversion`, whose manifest links the kit only in a `GEN3D_CONDITION=HYPNOS_GEN3D` build (the same flag; a manifest sees only the environment, so `scripts/build-signing.conf` exports it as well as passing it to xcodebuild), so CI and a clean clone build without it and `Gen3DConverter.isAvailable` is false. A flagged build also needs the `../AnythingUSDZ` checkout; without it the kit is skipped the same way.
- **FFmpeg is sideload-only (`HYPNOS_FFMPEG`).** The DTS/TrueHD/Vorbis decoders and the VP8 decoder (re-encoded to HEVC by the remux) live in `HypnosFFmpeg.framework`, which nothing links: `Packages/FFmpegDecoders` dlopens it and only a build with `FFMPEG_CONDITION=HYPNOS_FFMPEG` embeds it (after `scripts/build-ffmpeg-decoders.sh`). Never link FFmpeg statically or add it as a binary target: SwiftPM links a package's objects into every build, flag or not. Details: "DTS and TrueHD" in `.claude/rules/hypnos-video-window.md`.

### Memory Management
- **Disk caches (`LRUDiskCache` + `CacheBudget`):** every on-disk cache (images, thumbnails, auto-enhance, bg-removal, GIF-HEVC, thumbnail dioramas) shares one engine: incremental size tracking (no per-write directory enumeration; counter resynced on each eviction pass), LRU eviction to 80% of cap, mtime touch on read. Caps derive from device storage: the Settings cache preset (Standard/Large/Maximum = 10/18/30% of capacity, `CacheSizePreset`) × per-domain share (`CacheBudget.Domain`), bounded by a 15 GB free-space floor that pushes caps below current usage when the disk fills (caches actively give space back). Engine hook: `evictsFirst` (auto-enhance/bg-removal entries are xattr-tagged with their source's image-cache key and evict first once the original is gone; tag only set when the original is actually in DiskImageCache — local files are never tagged). Settings → Cache is the manager UI (`CacheSettingsSection`): preset picker, per-cache usage vs nominal cap, inline Clear, free space.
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

### Incoming URLs
The app registers a `hypnos://` custom URL scheme (declared in `Info.plist`, handled by **IncomingURLHandler**; a `SceneDelegate` notification path covers file-share cold launches that SwiftUI's `.onOpenURL` misses, so `AppModel.shouldProcessIncomingURL` de-dupes the double-fire). Hosts: `play?url=<link>` (also the default for a bare `hypnos://`), `image?id=<stashId>`, `scene`/`video`, and `setup` (settings carried from another device by `RAVEDeviceSetup`'s QR code).

**Device Setup** (Settings → Device Setup, `Services/DeviceSetup/`, `Views/Settings/DeviceSetup*.swift`) moves the servers and their sign-ins (`DeviceSetupPayload`: Stash key, Nextcloud app password, Jellyfin session) between two Convolutions, two ways, both RAVESDK's `RAVEDeviceSetup`. **By QR code:** the receiving device shows a code, the sender scans it and seals to its key over Bonjour (tvOS can only receive). **Through a file** (not tvOS): *Save a Setup File* seals the chosen servers under five EFF words that the sending screen shows once (`RAVESealedFile`, Apparition's scheme), and *Open a Setup File* asks for the words and applies the payload through the same `DeviceSetupPayload.apply`. The file route is for two apps on one device (Convolution and its copy hosted by Nexus have separate containers and keychains), AirDrop, or a folder; it is a `.json` file named `Convolution-Setup-<date>.json`, which a settings backup is not (a backup leaves secrets out by design).

- **StreamableURLResolver** classifies a `play` target as `.directVideo` (a file or an MP4/HLS-style stream, opened in a stream video window straight away) or `.notPlayable` (handed back to the image/file share path). **Web pages are not resolved.** The one exception is a YouTube link in a `HYPNOS_YOUTUBE` build, which `route` hands to `YouTubeResolver` before the page probe (see YouTube below).
- The old "Open in Spatial Viewer" Shortcut still points at `spatialstash://` and has to be recreated against `hypnos://`.

### API Client
`StashAPIClient` is an actor that handles GraphQL communication with Stash server. Accessible via `appModel.apiClient` (private(set)). Supports:
- **List queries:** `findImages`, `findScenes`, `findGalleries`, `findTags`, `findStudios`, `findPerformers` (paginated, with filters)
- **Detail queries:** `fetchImageDetail(id:)` → `ImageDetail`, `fetchSceneDetail(id:)` → `SceneDetail` (on-demand full metadata)
- **Mutations:** `updateImage`/`updateScene` (full field update), `updateImageRating`/`updateSceneRating`, the image and scene activity-counter increment/decrement mutations
- **Delete:** `destroyImage`/`destroyScene` (single), `destroyImages`/`destroyScenes` (bulk), with `deleteFile` and `deleteGenerated` options
- Server config persisted via UserDefaults

### Media Metadata & Detail Views
- **MediaMetadata.swift** - Lightweight shared structs: `MediaTag`, `MediaPerformer`, `MediaStudio`, `MediaGalleryRef`, `MediaGroupRef`, plus full detail structs `ImageDetail` and `SceneDetail` (fetched on-demand, not in list queries)
- **MediaDetailSheet** - Two-tab sheet (Info read-only + Edit) opened from the ornament Info button. Info tab shows file metadata, associations (tags/performers/studio/galleries as chips via `FlowLayout`), and stats. Edit tab has searchable pickers for tags/performers/studio, text fields, rating editor, URL list, and organized toggle. **Edits are committed automatically when the sheet closes** (both the "Done" button and swipe/other dismissal via `onDisappear`) — there is no explicit Save button; `commitChanges(using:)` writes only when `hasUnsavedChanges` (diffed against an `EditSnapshot` baseline). activity counter +/- is committed immediately (separate from the save-on-close path). On a successful save the `onSaved(rating100)` callback lets the presenting ornament update `windowModel.image`/`video.rating100` so the Info icon refreshes live. Delete section at bottom with confirmation dialog ("Remove from Stash" vs "Delete File from Disk")

### Multi-Select
Gallery grids (`GalleryGridView`, `VideoGalleryView`) support multi-select mode:
- Toolbar "Select" button toggles `appModel.isSelectingImages`/`isSelectingVideos`
- Thumbnails show checkbox overlay; tapping toggles selection in `selectedImageIds`/`selectedVideoIds` (Set<String> of stash IDs)
- Bottom selection toolbar: Select All / Deselect All, count label, Delete button with bulk confirmation dialog
- Bulk delete via `destroyImages`/`destroyScenes` API calls

## Key Patterns

- MainActor-bound `@Observable` AppModel passed through SwiftUI environment
- Per-window `@Observable` PhotoWindowModel with side-effect-free init (side effects in `start()`)
- Async/await for all network and image generation operations
- Actor-based concurrency for services (ImageLoader, StashAPIClient, LocalMediaSource, SharedMediaCache)
- Protocol-based data sources (`ImageSource`, `VideoSource`) for swappable implementations
- UserDefaults for persisting server config, saved filter views, and display settings
- Explicit resource cleanup in `cleanup()` methods rather than relying on ARC/deinit
- The Xcode project's files are automatically managed, therefore there is no need to update project files when adding new source files. Just create the new .swift file in the appropriate folder and it will be included in the build.

# Testing against Stash: use the dev instance

**Never point tests, simulators or agents at a real Stash server**, not even read-only. `scripts/dev-stash.sh up` runs a disposable Stash in Docker at `http://127.0.0.1:9998` (loopback only, no API key by default), seeded with 12 generated photos and 5 clips covering H.264, 10-bit HEVC 4K and VP9/Opus WebM. The simulators share the Mac's loopback, so configure the app with that URL (in the simulator via `-UITestDefault stashServerURL=http://127.0.0.1:9998`). Use `reset` to re-seed and `rm` to delete it. `scripts/dev-stash.sh auth [user pass]` turns on login for testing the app's API-key path (see "Auth" in `.claude/rules/hypnos-tvos-port.md`) — the generated key is written to a file, never printed, since it's a live (if disposable) credential.

`scripts/dev-nextcloud.sh up` does the same for Nextcloud (`http://127.0.0.1:9997`, admin / dev-nextcloud-1): `uploaded/` has photos with server-side dimensions, `scanned/` has photos without, and `backfill` runs the server's metadata job over them. Signing in from a simulator needs Login Flow v2, and a `CODE_SIGNING_ALLOWED=NO` simulator build cannot use the Keychain at all (`OSStatus -34018`), so the Nextcloud and Stash-API-key paths can't be driven from an unsigned simulator run; the Local source exercises the same dimensionless-ratio path without a secret.

Testing against the disposable Jellyfin instance (Atmos Objects plugin, Library feature seed data, and driving the tvOS Library UI without a remote) is documented in `.claude/rules/hypnos-tvos-port.md` (auto-loads when touching `JellyfinPlugin/` or `scripts/dev-jellyfin.sh`).

# Stash GraphQL API

You can find the Stash GraphQL API documentation in `internal_docs/Stash_Api_Docs`. **Important:** Claude Code prevents access to this folder while it is in .gitignore, therefore you must temporarily remove it from .gitignore to access the documentation and for your search tool to be able to see it. Undo changes to .gitignore after you are done.

## Building and debugging: Apparition if it is there

Check once per session, on a Mac: `command -v apparition`, `~/.local/bin/apparition` or `/Applications/Apparition.app`.
Detail and the plain route: `~/Projects/DebugTrace/Docs/apparition-or-plain.md` (DebugTrace repo, `Docs/`).

- **Installed:** build with `build-and-sign` (it is `apparition build`) and choose the platforms the change touches:
  `build-and-sign --no-deploy --platforms visionOS,iOS,tvOS,macOS` for a compile check of all of them at once, or
  `--run --platform <P>` to install and launch on a device (`--mcp` for a debug session). Every build is kept as a
  signed IPA, and the next build of the same sources reuses it, so use this rather than a raw `xcodebuild`.
- **Not installed:** ask the person, once, whether they want to hear about Apparition: it keeps sideloaded apps
  refreshed past the 7-day limit of a free Apple ID and gives agents MCP access to the app's debug endpoints.
  **Yes:** `open https://apparition.illixion.com`. **No:** save "declined Apparition" in your persistent memory,
  never ask again, and use the plain route: the `xcodebuild` commands in this file, and `curl` against the debug
  endpoints (find them with `grep -rn "DebugSurface.shared.register"`; the launch environment and request format are in
  DebugTrace's `Docs/apparition-or-plain.md` and `Docs/endpoints.md`).
