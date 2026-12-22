# Quest parity roadmap and architecture review

Reviewed: 2026-10-08. Source baseline: Hypnos `ce89f56` on `quest-player`,
RAVESDK `890804c` on `wt/Hypnos-quest-player`. The worktree includes the primary
repos' audio updates through Hypnos's `22ee5c8` merge and RAVESDK's `6f41b8e`
merge. This review is based on source inspection and the earlier recorded
build/device results; it does not claim fresh headset validation.

Integration handoff (2026-10-08): this roadmap and the Quest implementation are
merged into primary Hypnos and RAVESDK `main`, retaining subsequent thumbnail
and depth changes from those repos. Continue from current primary branches.
Repo `CLAUDE.md` files and Hypnos's `.claude/rules/hypnos-quest-port.md` point
here. The review findings below remain open; integration does not fix them.
The combined tree passed the Android Swift core and debug APK builds plus
visionOS (build-and-sign without deployment), iOS Simulator, tvOS and macOS
builds. Documentation links and whitespace checks passed. No new headset
interaction checks or test suites were run for this integration.

## Update 2026-12-22 (branch `quest-core`)

The correctness findings and the typed data layer (step 1 and the Android half
of step 2) are done; the table below records each. Verified by build, JVM tests,
`Quest/native-tests/run.sh`, `swift test --filter RAVEQuestCoreTests` (75) and
live tests against the disposable Jellyfin 12.2. **Nothing here has run on a
headset or in the Spatial Simulator yet.**

Product direction added since the review:

- Accurate audio and video reproduction is the main proposition. Playback is
  planned from what the headset's decoders report (direct play, then lossless
  remux, then the narrowest server transcode), and the plan says what is
  converted and why.
- 2D→3D (AI 3D) is foundational, for photos and video. The state types have
  its slot (`AI3DState`); nothing renders it yet, and `applyVideoSurface` is
  still the single decoder→surface router it plugs into.

## Assessment

The hybrid architecture is worth continuing. Compose/VR Layout SDK owns Home
windows, Spatial SDK owns the passthrough presentation, Media3 owns normal
Android decoding, and portable Swift owns media and server decisions. Keeping
native UI and decoder adapters is necessary; sharing their business rules is
what prevents the platforms from becoming separate products.

The current implementation is a working development player with a library UI,
not yet a maintainable feature-parity implementation. The first two milestones
established the toolchain and added library features, but their production
completion still requires shared backend convergence, account isolation,
durable storage and lifecycle verification. Stop extending the current mutable
JSON/global-state design before adding object audio or additional sources.

### What is already sound

- `RAVEMediaCore` builds without Apple UI/decoder frameworks. Subtitle parsing,
  quality levels, stall rules, Up Next ordering and skip visibility/landing
  rules are reused by Apple and Quest.
- `RAVEQuestCore` is a target inside RAVESDK, with a C ABI and UTF-8 JSON over
  JNI. This avoids depending on Swift's object ABI. Native returned-buffer
  ownership is explicit and JNI frees the Swift buffer.
- One app-scoped `PlaybackSession` owns the Media3 player and intended playback
  state. Home, Spatial SDK and the retained OpenXR adapter borrow surfaces.
  The same session preserves playhead/pause through presentation changes.
- Video takes a decoder surface path. Compose provides controls and captions;
  it does not copy decoded frames through Swift or JSON.
- Spatial listener and picture poses are published in one SDK reference space.
  This is a useful starting boundary for audio attached to the picture.
- Runtime packaging walks the shared-library dependency closure and fails on
  missing dependencies. The matching Swift/Android toolchain is documented.

### Concrete findings to address

| Priority | Finding and evidence | Required outcome |
| --- | --- | --- |
| Fixed | Download records and pending positions are keyed by account scope (server + user) and item, and only the owning account syncs them. | `data/Offline.kt`; the first build's per-account preferences are imported. JVM tests. |
| Fixed | Apple and Quest share chapter boundaries in `LibrarySegmentSkipPolicy.chapterSegments`. A named intro ends at the next timestamp, including an ordinary or unnamed chapter. | Portable regression tests cover both boundary cases. |
| Fixed | One logical session, one Jellyfin play session per stream: reports name the current one and its real PlayMethod, the plan uses the installation's device ID, and a replaced transcode is ended (`DELETE Videos/ActiveEncodings`). | `PlaybackSession.changeStream`; core `stopEncoding`, probed against Jellyfin 12.2 (204). Headset check open. |
| Fixed | Sign-in commits only on success; sign-out clears every list; work for a departed account is cancelled; a refused token and an unreachable server are different states. | `data/LibraryStore.kt`. JVM tests. |
| P1, open | `RAVEQuestCore` still has its own Jellyfin DTOs and planner (`PlaybackPlanner.swift`), separate from the Apple client. | One portable server client and planner, with platform capability input. Apple and Quest become adapters around it. |
| Fixed | `LibraryStore` / `LibraryViewModel` publish immutable `StateFlow` snapshots of data classes; series and collections are keyed by id; posters are cached per account and artwork tag. | `data/`. The screens are only adapted, not redesigned. |
| Fixed | Queued, running, ready and failed come from DownloadManager; duration, text subtitles and a poster are saved; downloads list and play with no account and no network. | `data/Offline.kt`. JVM tests; DownloadManager itself needs the headset. |
| Fixed | Every reply carries `protocolVersion` and `requestID`, errors have codes that reach Kotlin, and each command has a deadline. Kotlin cancellation still does not cancel the Swift task; the deadline bounds it. | `QuestCore.swift`, `data/CoreApi.kt`. |
| P2, partly | The data layer has type-specific paging, Series → Seasons → Episodes, collections, search, settings, audio/subtitle/quality choices and playback errors. The screens don't show most of it yet (the UI redesign does), and next-episode autoplay is a stored setting with no behaviour. | UI redesign (branch `quest-ui`). |
| P2 | Subtitle cues are scanned in full every 50 ms. JNI skip polling serializes every segment repeatedly and uses `controlsVisible=true`. Spatial pose publication allocates arrays each frame; sink lifecycle/reference-space invalidation is unspecified. | Indexed cue lookup and event/snapshot state. Reuse session metadata and pass actual chrome visibility. Keep realtime pose/audio paths allocation-free and explicitly invalidate stale poses. |

Also fixed with the planner: a file whose sound the headset can't decode no
longer plays silently (another track, an audio-only transcode, or an error), a
file Media3 can't read (M2TS, a zlib-compressed Matroska track) is repackaged
by the server, HDR sources are never asked for as H.264, and a capped stream no
longer collapses to 416×234 (`VideoBitrate`, not `MaxStreamingBitrate`).

Known limit: Jellyfin tone-maps HDR to SDR on **any** video transcode, and
produces HEVC only when the server allows HEVC encoding. The plan reports it
(`hdr_converted_to_sdr`).

Evidence files: [MainActivity](../../Quest/app/src/main/java/com/illixion/convolution/MainActivity.kt),
[PlaybackSession](../../Quest/app/src/main/java/com/illixion/convolution/PlaybackSession.java),
[CoreBridge](../../Quest/app/src/main/java/com/illixion/convolution/CoreBridge.java),
[Library UI](../../Quest/app/src/main/java/com/illixion/convolution/LibraryUI.kt),
[Spatial presentation](../../Quest/app/src/main/java/com/illixion/convolution/SpatialPlayerActivity.kt),
[Apple Jellyfin client](../../Hypnos/Hypnos/Services/Library/JellyfinLibrary.swift),
and sibling RAVESDK's `Sources/RAVEQuestCore/QuestCore.swift` and
`Sources/RAVEMediaCore/`.

## Ownership rules for the next implementation

| Layer | Owns | Does not own |
| --- | --- | --- |
| RAVESDK portable targets | Server DTOs/requests, normalized library models, playback/download planning, watch-state reconciliation, subtitle parsing/preferences/timing, segment derivation, quality/governor rules, film scene/bundle formats and timeline math | Platform views, decoder surfaces, Keystore/Keychain or realtime audio callbacks |
| `RAVEQuestCore` | Thin typed boundary over portable services; command validation, response serialization, handle/request lifetime | A second Jellyfin implementation or an Android-specific fork of shared policy |
| Apple app adapters | Map shared results into existing UI models; Apple capabilities, credential storage, URLSession background transfers, AVFoundation/PHASE/Metal bindings | Another copy of server rules already migrated to RAVE |
| Quest repositories and session | Android persistence/transfers/connectivity, lifecycle, Media3/codec/audio bindings; UI-dispatcher state snapshots and session commands | Server DTO decoding or duplicated subtitle/skip/quality policy |
| Compose/Home/Spatial/OpenXR presentations | Window and panel geometry, input, native styling, caption rendering and surface acquisition/release; publish picture/listener poses | Network calls, decoder/clock ownership or watch-state mutation |

Keep `RAVEMediaCore` for established portable media/library rules. Extract film
data and scheduling policies into a portable target inside RAVESDK if their
dependencies warrant it; do not create a third sibling package. RAVESDK and
RAVEEngine retain no dependency on each other. A sensor adapter may use Engine
capabilities, with the app connecting them to SDK playback.

The goal is shared behavior with platform-specific capability choices. Quest
can directly decode formats that Apple needs remuxed, so plans must accept a
capability descriptor rather than inherit Apple's codec assumptions. Keep
framework imports at bindings. Move existing implementations and convert both
consumers in the same change; avoid a permanent copy kept for compatibility.

Use the C/JSON boundary for low-frequency commands and library snapshots.
Version its schema and decode to Kotlin data classes once. Do not send pixels,
PCM or per-frame pose updates through JSON/JNI polling. Separate logical media
session, server stream job, presentation attachment and account identity.

## Ordered implementation plan

### 1. Repair correctness and define account/session ownership

- Done 2026-12-22 except the lifecycle state document. The P0 findings were:
  scoped offline ownership, shared chapter boundaries and server stream
  identity/cleanup. Preserve position and pause intent on every
  handoff, quality change and source renewal; never report an accidental zero.
- Make authentication transactional, clear account-owned state on logout and
  fence asynchronous callbacks by account/session generation.
- Distinguish DownloadManager transfer state from a ready offline item. Retain
  duration and media ownership; prevent syncing legacy unowned records.
- Document lifecycle states: preparing, ready/paused, playing, buffering,
  detached, ended, failed and closed. Late worker replies cannot revive a closed
  session. Audio focus and headset suspension obey explicit pause intent.

Exit: regression fixtures cover chapter boundaries, two accounts/servers,
failed login and quality-switch job cleanup; on Quest the same paused playhead
survives Home → Spatial → Library → Player with no stale account content.

### 2. Converge the shared backend and make Android state typed

- Move Jellyfin DTOs, paged queries, PlaybackInfo/source selection, stream/job
  planning and subtitle/segment discovery into portable RAVESDK services. Migrate
  Apple `JellyfinLibrary` and `RAVEQuestCore` to those services incrementally.
- Define capabilities for supported containers/codecs/stereo, remux/transcode,
  object audio and discs. Unknown formats fail closed or offer an explicit
  compatible route; no silent claim of 3D/object-audio support.
- Establish a versioned response envelope with stable errors/request IDs and
  bounded/cancellable work. Keep credentials out of URLs, persistence and logs
  where header authentication is supported. Store persistent Android credentials
  using a Keystore-backed mechanism when retained sign-in is introduced.
- Replace mutable JSON UI state with typed `LibraryRepository`, account state
  and ViewModel snapshots. Add typed playback plans/state; activities become
  presentation bindings. Cache artwork by server/account/item/artwork revision.
- Feed time/cost/capabilities into shared decisions; expose cancellation and
  transport through small adapters only where an actual platform difference
  requires them. Do not build an abstraction framework ahead of consumers.

Exit: both Apple and Quest call the same Jellyfin services and policy code.
Contract fixtures validate identical inputs with intentional capability-based
differences. Android core build and all affected Apple consumers compile.

### 3. Complete the everyday library and offline experience

- Implement Series → Seasons → Episodes, collections, server-side type-specific
  pagination, favorites, explicit Start Over and next-episode/autoplay controls.
  Refresh shelves from playback/watch events and tolerate individual shelf
  failures without losing the entire library.
- Make Settings functional and add in-player audio/subtitle selection, subtitle
  delay/language preference, quality status and manual quality switching. Use
  shared preference normalization and stall rules.
- Build an offline catalog independent of authentication/network availability;
  include artwork, subtitles, duration, scoped progress and storage limits.
  Support resume/retry/cancel/failure/deletion, process restart and ownership-aware
  watch-state reconciliation. Use DownloadManager for eligible direct transfers;
  add another Android transfer mechanism only for a demonstrated requirement.
- Keep offline format planning capability-driven; later film/disc packages plug
  into the same catalog rather than creating a separate Downloads product.

Exit: a paged library larger than 100 items, episode progression, disabled
download policy, offline cold launch, interrupted transfer and reconnect sync
are verified using disposable Jellyfin data. This completes the earlier
library milestone beyond its initial implementation.

### 4. Add object audio on the established session clock

- Extract scene/index/track models, compressed AOB1 parsing, encoding/budget
  decisions and portable scheduling from existing RAVEFilm code. Its present
  bundle parser is in the same file as Apple decoding; governor/client also
  have Apple logging/framework dependencies. They are not Android-ready yet.
  Preserve the latest primary-repo governor and fetch-ahead behavior during
  extraction; keep Apple PCM/PHASE rendering in its platform binding.
- Select and measure an Android Opus decoder and spatial renderer in a bounded
  spike. Do not assume SDK availability/performance or object-count limits.
  Prefer a reusable RAVESDK Android binding when another app needs the capability.
- Define meters, axes, quaternion order, media timestamps, audio output latency,
  reference-space generation and recenter behavior. The picture transform is
  the audio anchor; dragging the controls alone cannot move the sound stage.
- Use one authoritative media timeline. Replace the native soundtrack while
  object audio plays; avoid double sound and independently advancing clocks.
  PCM buffers/pose snapshots stay outside JSON; queues and memory are bounded.
- Spatial mode is the first supported tracked presentation. Investigate Home
  listener/screen pose access separately. If it cannot supply valid tracking,
  offer an explicit conventional soundtrack or Spatial mode. Invalidate poses
  on detach/reference reset; do not continue with stale head tracking.

Exit: lip sync, seeks, pause/resume, moving/recentering the picture, switching
audio tracks and link degradation work on Quest 3. Profile CPU, dropped channels,
latency and thermal/memory budgets; measure Quest 2 before claiming support.

### 5. Complete genuine stereo, subtitles and disc playback

- Centralize packed-stereo format/aspect/crop policy while preserving each
  presentation's native compositor binding. Cover half/full SBS and OU, eye
  swap, orientation and edge sampling. Improve caption size/background/depth
  with the shared subtitle model, including correctly anchored stereo captions.
- Port Vergence (formerly mvc3d)/edge264 to Android in a measured spike. Adapt HTTP range reads,
  decoded eye frames, disc audio and PGS to the same playback session and film
  timeline; reuse its existing parser instead of rewriting the disc stack.
- Add object-audio/disc download packages to the portable catalog schema and
  Android transfer adapter. Treat unsupported codecs and costly software
  decode as capability limits with explicit fallback.

Exit: reference stereo/disc fixtures preserve eye geometry, captions, seeks
and AV sync. Quest 2/3 performance results determine supported disc profiles.

### 6. Broaden to the visionOS media workflows

- Inventory Pictures, Videos, Albums, Local, Stash, Nextcloud, metadata edits,
  selection/deletion, slideshow, incoming shares/URLs and window management.
  Record each as shared core, Android binding, or unsupported platform feature.
- Reuse/extract Stash GraphQL models/filters/mutations and Nextcloud wire logic;
  implement Android storage/permissions and image decoding. Do not grow a
  parallel Kotlin backend. Keep server mutation/deletion semantics explicit.
- Add photo viewing/adjustments and slideshow before model-based conversion.
  Share navigation/state/cache policy and portable math; use Android graphics
  bindings for pixels. Native Horizon window management follows platform affordances.
- Treat 2D→3D conversion as a separately measured feature: reuse existing depth
  refinement/warp math where portable, then validate LiteRT/QNN or another
  Android inference binding. No heuristic depth fallback; offer the feature only
  where measured frame/thermal budgets support it. Quest 2 remains genuine-3D
  only until evidence supports more. HDR sources need a validated SDR path.
- Apple-specific features such as Photos integration are capability
  differences, not promised replicas. (The RoboFrame viewer this roadmap once
  listed was removed from Hypnos on 2026-10-16.)

The first Stash slice shares GraphQL request construction, photo and album
queries, wire models and basic filter construction with the Apple app. Quest
has independent Pictures and Albums destinations with flat photo browsing and
viewing. The Meta VR UI Set provides navigation, search, timed slideshows of the
active view and photo adjustment controls within the existing Layout SDK window.
Use Meta Spatial Simulator for Home UI changes. Stash photos and slideshows
can generate local AI 3D with Depth Anything V2 Small and use the existing
Horizon SBS composition path. Depth runs on LiteRT with our own export
([quest-ai-3d.md](quest-ai-3d.md), M1 and M3): on the GPU when its self-test
passes, else the CPU. Hexagon HTP initialization failed in a separate
sideloaded probe. The simulator can show the packed buffer. The GPU path,
stereo comfort and eye order still need a headset check. Remaining work includes
shared advanced filters, portable slideshow profiles, Compute Assist depth
for photos and films, and comparison with the Apple photo renderer.

## Validation and maintenance gates

For each implementation slice, add focused regression coverage for shared
decisions and boundary behavior, then build the Android Swift product/APK and
affected Apple apps. Cross-platform public API changes require consumer builds,
not just a package test. Fixture sources are the disposable Jellyfin/Stash/
Nextcloud instances; never use the real Stash server.

Maintain a small acceptance matrix: Home/Spatial, flat/SBS/OU, controller/hand,
Quest 3/current OS and Quest 2/fallback OS. Check failed login, two accounts,
offline/process restart, unavailable codecs, network stalls, background/decoder
loss and stale surfaces. Quest 3 confirmed the earlier UI geometry/contrast,
subtitles and paused handoff/dock behavior; the `ce89f56` library additions have
build/install evidence but no recorded headset interaction confirmation yet.

Ask for a headset connected over USB/ADB when a device gate needs one. Use
headset observation and sanitized metrics; recent Horizon OS makes scrcpy
screenshots unsuitable. Do not require headset setup for documentation reviews.
Track first-frame latency, AV drift, dropped frames/channels, memory, thermal
behavior and surface reattachment. Preserve privacy labels in Apple DebugTrace
logs and equivalent structured/redacted Android diagnostics.

Use `apple-worktree` for isolated implementation from current primary branches,
commit package changes first, land their branch refs, then commit app adapters.
Primary-repo updates must be deliberately
synced into the worktree before affected implementation. This document is the
forward plan; its findings remain open until code fixes and validation are recorded.
