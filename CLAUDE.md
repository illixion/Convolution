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
is in `.claude/rules/hypnos-ios-port.md` (auto-loads (Claude Code only) when touching `Views/IOS/`, `PlatformShims.swift`,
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

## macOS

Native SwiftUI on macOS 26 (`SUPPORTED_PLATFORMS` adds `macosx`,
`MACOSX_DEPLOYMENT_TARGET = 26.0`) — not Catalyst, not Designed-for-iPad.
Compile check:

```bash
xcodebuild -quiet -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'generic/platform=macOS' build CODE_SIGNING_ALLOWED=NO
```

## UI Tests (XCUITest)

```bash
./scripts/run-ui-tests.sh                                   # whole suite, ~3.5 min
./scripts/run-ui-tests.sh WelcomeFlowUITests                # one class
./scripts/run-ui-tests.sh WelcomeFlowUITests/testSkipDismissesTheFlowAndLandsInTheApp
```

`HypnosUITests` is the app's only test target (XCUITest is the only way to drive a visionOS app's UI). Always run it
through the script, which keeps `-collect-test-diagnostics never` (a passing run otherwise hangs 600 s). How the suite
is wired (shared accessibility identifiers, `-UITestDefault` launch arguments, `AppLauncher.baseline`, device-only
Spatial 3D) is in `.claude/rules/hypnos-ui-tests.md` (auto-loads (Claude Code only) when touching `HypnosUITests/`).

## Area guides (path-scoped rules)

The design notes and device findings live in `.claude/rules/`, one topic per file. **Claude Code loads these automatically**
when you read or edit a file matching the globs in a rule's frontmatter. **Other agents (Codex, Copilot, ...) must read the
matching file before editing those paths.** Read it directly too when you start on an area without having opened its files.

| Rule file | What is in it / read when working on |
| --- | --- |
| `hypnos-app-structure.md` | Scenes, immersive spaces, forearm remote, App Intents, `AppModel` |
| `hypnos-window-manager.md` | Windows tab, summon / close, invisible-window workaround |
| `hypnos-browsing.md` | Library sources, tabs, Now Playing, Filters / On This Device, Albums |
| `hypnos-services-memory.md` | Service catalogue, disk caches, textures, memory pressure |
| `hypnos-incoming-urls.md` | `hypnos://` URLs, stream URL handling, Device Setup |
| `hypnos-stash-api.md` | Stash GraphQL client, media detail sheet, multi-select |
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
| `hypnos-ios-port.md`, `hypnos-tvos-port.md`, `hypnos-macos-port.md`, `hypnos-quest-port.md` | One file per platform port (Quest: also the handoff state and next work) |
| `hypnos-ui-tests.md` | XCUITest wiring |

Invariants that bite outside the files above, so they stay here:
- **Every photo-viewer geometry request goes through `WindowResizeCoalescer`.** visionOS has no window-position API, so each granted resize is also an uncorrectable move.
- **`AppModel.init` sets `RAVEMediaPolicy.depthCacheCap`.** Remove it and the depth cache never evicts.
- **Never write to `HypnosDefaults.store` from anything that runs during playback** (a progress timer, a per-report save). Any write, any key, makes every `@AppStorage` view on that store update, a ~40 ms main-thread stall measured on the Vision Pro (2026-11-09), and the flat Metal player draws on the main thread, so it drops frames. Periodic state goes to a file written off the main actor (`YouTubeWatchHistory`'s outbox is the example).
- **Apple TV is read-only for destructive changes** (decided 2026-12-03): `MutationPolicy.allowsDestructiveChanges` is false on tvOS. Any shared view or call that deletes, or rewrites shared or server data (Stash edits and counters, Jellyfin metadata and playlists, server setup, file deletes), hides itself *and* calls `MutationPolicy.require()` at the entry point. Ratings, Watched and Favorite are allowed. See `.claude/rules/hypnos-tvos-port.md`.
- **Fake-3D needs real depth.** No depth model and no cache means the flat 2D player, never a heuristic warp.
- **AI 3D works at 1080p60 at most** (`AI3DLimits`; a Vision Pro M5 drives no more, the depth model being the limit): it asks servers for 1080p, decodes anything bigger scaled, and only a per-video switch lifts it. New AI 3D sources must honour it (`limitsAI3DPicture`). Details and the measurements: `.claude/rules/hypnos-ai-3d-video.md`.
- **An App Store build never does Dolby processing itself** (decided 2026-10-10, narrowed 2026-11-01): only the OS codecs and renderers read a Dolby Vision RPU or decode TrueHD (AudioToolbox decoding AC-3/E-AC-3 for Stable Audio is the OS's codec, so it ships in every build); when a picture needs converting, the server does it. The sideload (GitHub) edition may decode TrueHD and DTS on the device with ffmpeg behind its own compilation condition (`HYPNOS_FFMPEG`), and since 2026-11-04 may also process Dolby Vision itself behind a second one (`HYPNOS_DOVI`, which needs `HYPNOS_FFMPEG`): reading and rewriting RPUs with FFmpeg (profile 7 → 8.1 in the remux) and applying them in our own shaders (3D, adjustments). Neither is ever compiled into a submission build.
- **YouTube is sideload-only (`HYPNOS_YOUTUBE`).** Nothing YouTube may compile into a submission build; build all four platforms both with and without `YOUTUBE_CONDITION=HYPNOS_YOUTUBE` before committing.
- **Private RealityKit 3D tuning is sideload-only (`HYPNOS_PRIVATE_API`).** Raw Splat 3D (the photo viewer's 3D menu: two-pass MXI rendering off, the raw gaussian splats, sharp from the side) and Settings → Developer → Spatial 3D Tuning live in `Services/PrivateSpatial3DTuning.swift`. Two levers: hidden `ImagePresentationComponent` stored properties bound by `@_silgen_name` (weak-linked and `dlsym`-checked, since the deployment target is 26.0), and CoreRE's MXI renderer overrides, which `re::Defaults` reads as `com.apple.re.<key>` from `UserDefaults.standard`; they are put in the in-memory registration domain at launch (`installAtLaunch`, before RealityKit starts), so nothing persists into a build without the flag. Key list, read sites and when each applies are in that file. Build all four platforms with and without `PRIVATE_API_CONDITION=HYPNOS_PRIVATE_API` before committing.
- **Larger depth models are sideload-only (`HYPNOS_NC_MODELS`).** Depth Anything V2 Base and Large are CC-BY-NC-4.0 (the user's decision, 2026-11-07: offer them in the sideload edition only). With `NC_MODELS_CONDITION=HYPNOS_NC_MODELS` the AI Models sheet offers them as downloads (`Services/NonCommercialDepthModels.swift`, whole-file gated) after showing the licence and "non-commercial use only"; a submission build contains no name, URL or UI of them. Build all four platforms with and without the flag before committing.
- **DTS:X object audio is sideload-only (`HYPNOS_DTSX`).** The Atmos Objects plugin decodes a DTS:X track's objects on the server with harletty, and offers that track only to a client that lists `dtsx` in `objectCodecs` (`Services/ObjectAudioEdition.swift`, sent with every `AtmosObjects/` request). A submission build never lists it, so it is never offered one; nothing DTS is compiled into the app either way. Build all four platforms with and without `DTSX_CONDITION=HYPNOS_DTSX` before committing.
- **Generated 3D is a private spike (`HYPNOS_GEN3D`).** The photo viewer's 3D menu (visionOS) can turn a picture into a wrap-around model through `Gen3DServer/` (the private image-to-3D gateway on the `ai` host; its README has the contract and the engines), shown in a volume of its own (`Views/Gen3D/`, `Services/Gen3D/`; server address and token under Settings → Developer → Generated 3D). The app talks to one engine-neutral contract, so no model or licence is tied in: engines (TRELLIS.2, Hunyuan3D 2.1) live only on the server. The flag stays empty in every submission build; build all four platforms with and without `GEN3D_CONDITION=HYPNOS_GEN3D` before committing. The GLB-to-USDZ converter (`AnythingUSDZKit`, ~5 MB, a still-unpublished sibling checkout) is linked through `Packages/Gen3DConversion`, whose manifest links the kit only in a `GEN3D_CONDITION=HYPNOS_GEN3D` build (the same flag; a manifest sees only the environment, so `scripts/build-signing.conf` exports it as well as passing it to xcodebuild), so CI and a clean clone build without it and `Gen3DConverter.isAvailable` is false. A flagged build also needs the `../AnythingUSDZ` checkout; without it the kit is skipped the same way.
- **FFmpeg is sideload-only (`HYPNOS_FFMPEG`).** The DTS/TrueHD/Vorbis decoders and the VP8 decoder (re-encoded to HEVC by the remux) live in `HypnosFFmpeg.framework`, which nothing links: `Packages/FFmpegDecoders` dlopens it and only a build with `FFMPEG_CONDITION=HYPNOS_FFMPEG` embeds it (after `scripts/build-ffmpeg-decoders.sh`). Never link FFmpeg statically or add it as a binary target: SwiftPM links a package's objects into every build, flag or not. Details: "DTS and TrueHD" in `.claude/rules/hypnos-video-window.md`.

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

Testing against the disposable Jellyfin instance (Atmos Objects plugin, Library feature seed data, and driving the tvOS Library UI without a remote) is documented in `.claude/rules/hypnos-tvos-port.md` (auto-loads (Claude Code only) when touching `JellyfinPlugin/` or `scripts/dev-jellyfin.sh`).

# Stash GraphQL API

You can find the Stash GraphQL API documentation in `internal_docs/Stash_Api_Docs`. **Important (Claude Code only):** Claude Code prevents access to this folder while it is in .gitignore, therefore you must temporarily remove it from .gitignore to access the documentation and for your search tool to be able to see it. Undo changes to .gitignore after you are done.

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
