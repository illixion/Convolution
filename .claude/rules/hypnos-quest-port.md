---
paths:
  - "Quest/**"
  - "docs/plans/quest-parity-roadmap.md"
---

# Convolution: Quest port

## Resume here

`docs/plans/quest-parity-roadmap.md` is the forward plan (findings, ownership
boundaries, exit criteria); `Quest/README.md` has the toolchain/deployment
recipe and device observations. Read both before extending features.

As of 2026-12-22 (branch `quest-core`) the correctness findings are fixed and
the app has a typed data layer; none of it has run on a headset. Next: the UI
redesign on that layer, then one shared Jellyfin client and planner in RAVESDK
(`RAVEQuestCore` still has its own). AI 3D and accurate AV reproduction are the
two core features; object audio comes after.

## The UI (`com.illixion.convolution.ui`)

Side rail, one back stack per destination, dark UI Set theme. `ui/theme`,
`components`, `contracts` and `shell` belong to the shell; each screen folder has
one owner and one `app/strings/<area>.json` (`docs/plans/quest-ui-redesign.md`
§10 has the map, the entry points, the components and the UI Set gotchas). Screen
code never owns another owner's folder.

## The data layer (`com.illixion.convolution.data`)

- UI reads `StateFlow` snapshots and sends requests: `LibraryViewModel` /
  `LibraryApi` (app-scoped `LibraryStore`), `StashViewModel`, `NowPlaying.state`
  for the live player, commands on `PlaybackSession.current()`. Get instances
  from `data/platform/AppGraph`. Never put network calls or JSON in UI code.
- Everything outside `data/platform/` is plain Kotlin, testable on the JVM
  (`org.json` is stubbed there: the layer uses kotlinx.serialization).
- Work started for an account runs in its `accountScope`, so sign-out cancels it.
  Offline records are keyed by `offlineScope(server, user)`; a position is only
  sent by the account that watched it.
- The plan is chosen from `deviceCapabilities` (MediaCodecList): direct play,
  lossless remux, then the narrowest transcode. Never convert video unasked
  after an error: only Remux and ConvertAudio recover automatically
  (`automaticRecovery`), and both are announced.
- A quality level is the video's bitrate alone. The picture is asked at the
  source's size (Jellyfin shrinks it below its own bitrate table, see
  `serverWidthLimit`), and the sound follows `LibraryAudioPreference`, lossless
  or copied by default. Only a very poor link steps the sound down (5.1, then
  stereo), and the plan says so (`audio_lossy`, `audio_downmixed`,
  `audio_network`). Jellyfin's AAC encoder stops at 5.1.
- A session is one logical title (`logicalID`); each server stream under it has
  its own `playSessionID`. Change streams only through `changeStream`, which
  keeps position, pause intent and tracks and ends the replaced transcode.

## Architecture constraints

- `RAVEMediaCore` shares subtitle parsing, Jellyfin HTTP construction, quality/
  stall rules, Up Next ordering and segment policy with Apple. RAVEUI re-exports
  it. `RAVEQuestCore` exposes UTF-8 JSON through a C ABI/JNI. It still contains
  duplicated Jellyfin DTOs/planning; the roadmap explicitly retires that debt.
- Shared capabilities become targets inside RAVESDK or RAVEEngine; never a third
  sibling package. SDK and Engine do not depend on one another. Keep decoder,
  credential-store, graphics and UI framework bindings platform-specific.
- Compose owns library/settings/controls. `PlaybackSession` owns the one player,
  audio/clock, subtitles and reports; Home/Spatial/OpenXR activities borrow
  surfaces. Preserve time, pause intent and chosen tracks across every switch.
  Separate logical session identity from Jellyfin job identity and account.
- Never send frames, PCM or realtime pose updates through JSON polling. Spatial
  poses use one SDK reference space, meters and xyzw quaternions. Pose lifecycle,
  audio clock alignment and Home tracking access still need implementation.
- The native OpenXR presentation is retained behind the DEBUG fixture's
  `presentation: "native"`; normal playback uses Home or Spatial SDK.

- Smooth Motion (2026-11-07, analysis-workers step 8; README "Smooth Motion from
  an analysis computer"): per-frame analysis data stays native. VGAT chunks are
  parsed in C++ (`cpp/analysis/`) and go straight into GL textures; never route
  fields through the Swift core's JSON. The decoder borrows
  `SmoothMotionRenderer`'s SurfaceTexture only while a coordinator track exists;
  release the renderer before a presentation's surface is destroyed
  (`PlaybackSession.releaseSmooth`). The pairing C is a vendored copy of
  Controller Bridge's `protocol/` (`cpp/third_party/controller-bridge/VENDORED.md`):
  change it upstream first. The paired channel is TLS 1.2 PSK through Bouncy Castle.
  2D titles use `smooth-motion-2d` (the same pass, mono) and, on an HDR display,
  `ai-hdr` (gain grid into a PQ window); one coordinator player name per
  workload. The AI 3D depth warp exists but isn't wired: no AI 3D presentation yet.

## Device-proven details to preserve

Quest 3 on Meta VR OS SDK 207 confirmed Home HEVC and packed SBS playback,
sound, transport, subtitles, library contrast/layout, movable secondary Settings
window, picture dragging, following controls and paused-playhead handoffs/dock.
Caption/control compositor layers at higher density improved softness but did
not establish a resolution or performance benchmark. Controller versus hand
input is not separately confirmed; Quest 2 and older-OS fallbacks need checks.

Never use an Android Toast: on Quest 3 the Horizon shell draws it on a huge
forced display of its own, which took GPU memory from 0.8 to 4.4 GB and got the
app killed (2026-12-22, once taking the shell with it). Say things in the app's
own UI: `data/PlayerMessages` for the player; `PlayerMessagesTest` fails on a Toast.

`ConvolutionRenderersFactory` gives the FLAC decoder 512 KB of input: its 32 KB
default stops 24-bit 7.1 (TrueHD converted by the server) after a few seconds.

Direct video panels bind ISDK interaction in `panelSetup` after SceneObject
creation. Captions use `NoCollision` so they cannot intercept picture input.
Initial placement waits for a valid head pose and seeds previous picture pose
immediately; otherwise the follow-controls transform applies placement twice.
Half SBS/OU must not apply the squeeze twice through pixel aspect ratio. Native
eye crops inset one pixel to avoid an adjacent-eye filtering seam. These were
device-found fixes; preserve them when refactoring presentation bindings.

Home stereo is gated by OS SDK 207; older releases route stereo into Spatial
mode. Secondary windows have the SDK's inline fallback. Series/season and
collection state exist in the data layer but have no dedicated screens yet. Object
audio is not rendered; film/disc package downloads and fake-3D video remain.

## Build and validation

Use the matching open-source Swift 6.3.3 toolchain and Android Swift SDK, not
Xcode's Swift. Set `SWIFT_ANDROID_BIN`, `SWIFT_ANDROID_BUNDLE`,
`ANDROID_NDK_HOME`, `ANDROID_HOME` and JDK 21's `JAVA_HOME` as documented in the
README, then run `./Quest/build-core.sh` followed by
`./Quest/gradlew -p Quest :app:assembleDebug`. Build scripts resolve sibling
RAVESDK by relative path and package the arm64 runtime dependency closure.
Generated SDK/native libraries/APKs stay ignored. Build from the actual
`apple-worktree` app directory when working in isolation.

After shared API changes, compile the Android Swift product/APK and affected
Apple consumers on visionOS/iOS/tvOS/macOS. Use `~/bin/build-and-sign --no-deploy`
for the visionOS check and the established platform checks for other targets.
Record new build/device evidence separately from earlier confirmations.

Use disposable Jellyfin/Stash/Nextcloud fixtures; never use the real Stash
server. Request a Quest 2/3 connected via USB/ADB when a device gate requires
one. Recent Horizon OS makes scrcpy screenshots unsuitable; use headset
observations and sanitized logs. Do not log credentials, URLs or user titles.
The debug launch fixture is deleted after reading and must remain DEBUG-only.

## Cross-repo handoff

Commit shared-package changes first and `apple-worktree land` their branch
refs, then commit app bindings. Updating a clone alone does not update the
primary package `main`; perform the explicitly authorized integration there.
When continuing after this merge, create any requested new worktree from the
current primary branches so later audio/depth changes are included. Update the
roadmap when findings close, including validation evidence rather than just
changing their status.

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
