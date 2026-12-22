# Quest AV fidelity plan

Status: research and plan only, written 2026-12-22 on branch `quest-av` (base `f965e3f2`). No app code
changed. Nothing here was measured on a headset: every hardware claim is either cited or marked
**unverified** with the probe that settles it (§9).

Read with: `quest-parity-roadmap.md` (correctness and ownership work, still a prerequisite) and
`quest-ai-3d.md` (AI 3D, the other foundational track; not covered here).

Evidence labels: **Doc** = vendor or library documentation; **Source** = read in the code (ours or the
library's); **Unverified** = needs the named probe.

## 1. What "accurate reproduction" means on Quest

Convolution's promise is that the file's picture and sound arrive as they were made, for nearly any
file. On Quest that becomes five testable rules:

1. **Never silently drop or degrade.** A track the headset can't decode is routed elsewhere (another
   decoder, the server) or the app says what it is playing instead.
2. **Objects and channels reach the renderer intact.** No silent step-down to stereo or 5.1 when an object
   track exists (the Apple app's owner rule of 2026-11-23).
3. **Dynamic range is converted by a known tone map**, chosen by us, not whatever a decoder happens to do.
4. **Cadence follows the content**: the display rate is set for 23.976/24/25/30 fps material.
5. **Colour primaries, transfer and range are carried explicitly** from container to compositor.

What cannot be promised on this hardware is in §8. Product copy should promise the rules above, not
"reference accurate".

## 2. How the Apple app does it

| Area | Mechanism (source) |
|---|---|
| Object audio | The Jellyfin plugin decodes on the server: TrueHD (truehdd), E-AC-3 JOC (Cavern), DTS:X (harletty, only for clients that list `dtsx`). Serves `scene.json`, per-segment events (gain, position, ramp), and audio as 16-bit FLAC groups (≤ 8 channels, TPDF dither) or an AOB1 bundle (one mono AAC or Opus stream per element). `RAVEFilm` renders each element as a spatial source, picks the bitrate (`FilmAudioGovernor`), keeps the elements sample locked, time-stretches, adds room reverb, plays offline (`JellyfinPlugin/README.md`, `.claude/rules/hypnos-film-player.md`). A disc's 5.1 plays through the same stage as pinned objects. |
| Containers | AVFoundation, else on-device Matroska/WebM → fMP4 HLS remux (`Packages/MatroskaRemux`), else WebKit or a server transcode. |
| Codecs | OS decoders (H.264, HEVC, VP9, AV1 where the chip has it, AAC, AC-3, E-AC-3, Opus, FLAC, ALAC, MP3). Sideload build only: DTS, DTS-HD MA, TrueHD, Vorbis (to 24-bit ALAC) and VP8 (re-encoded to HEVC) through FFmpeg (`Packages/FFmpegDecoders`, `HYPNOS_FFMPEG`). |
| HDR | HDR10, HLG and Dolby Vision through VideoToolbox / `AVPlayerLayer`, or Metal with PQ/HLG EDR metadata; display criteria match the content frame rate. The server can convert DV profile 5 to HDR10. Sideload only: DV profile 7 → 8.1 and RPU handling (`HYPNOS_DOVI`). |
| 3D and projection | MV-HEVC, packed SBS/TB, VR 180/360/fisheye with format detection (own sphere renderer), Blu-ray MVC through Vergence/edge264 (`vergence`). |
| Subtitles | Own overlay: SRT, VTT, ASS as text, PGS bitmaps, embedded Matroska tracks, server and SubDL tracks, AI captions, burned-in subtitle OCR. |
| Audio tools | One equalizer for every path (`hypnos-audio-eq.md`), output-latency compensation. |

## 3. What Quest 2, 3 and 3S support

### 3.1 Containers (Media3 1.5.1, the app's version)

- **Doc:** progressive MP4, FMP4, Matroska, WebM, MPEG-TS, MPEG-PS, Ogg, FLAC, WAV, MP3, ADTS, AMR, FLV
  (not seekable); HLS with TS or fMP4 ([Media3 formats][media3]). Android needs no Matroska remux.
- **Source:** `MatroskaExtractor` handles only header-stripping compression. A track with zlib compression
  (common for VobSub, possible for any track) raises a `ParserException` for the **whole file**, in 1.5.1
  and in the current 1.12 branch. The Apple remux inflates zlib subtitle frames. Probe P7.
- **Source:** `TsExtractor` assumes 188-byte packets, so 192-byte Blu-ray M2TS is expected to fail; ALAC in
  Matroska is not mapped in 1.5.1 (it is in later releases). P7.
- **Source:** WMV/ASF and RealMedia have no extractor. These fall to the server.

### 3.2 Video decoders

| Codec | Quest 2 | Quest 3 / 3S | Evidence |
|---|---|---|---|
| H.264 8-bit, HEVC, VP9 | yes | yes | Doc: [media requirements][media-req] |
| AV1 | no hardware decoder | yes | Doc: [media requirements][media-req], [browser video][browser] |
| VP8 | unverified | not hardware decoded | Doc: [browser video][browser]; software decoder P1 |
| HEVC Main10, VP9 profile 2 | unverified | unverified | P1 |
| H.264 Hi10P | unverified, expect none | unverified, expect none | P1; server transcode |
| MPEG-2, MPEG-4 ASP, VC-1 | unverified | unverified | P1; else server |
| `video/dolby-vision` | unverified | unverified | Meta lists DV profiles 5 and 8 as optional for media apps and its own apps show DV, which does not show a third-party app can open the decoder. P1, P6 |
| MV-HEVC (both eyes) | unverified | unverified | Meta prefers MV-HEVC for 3D; Media3 release notes mention no MV-HEVC support. P6 |

Meta adds that some codecs may be restricted by region, so the app must query `MediaCodecList` at run time
and never assume a table.

### 3.3 Audio decoders

- **Doc:** AC-3 (`audio/ac3`, 2D), E-AC-3 (`audio/eac3`) and E-AC-3 JOC (`audio/eac3-joc`) are listed as
  supported; AC-4 is not ([Android audio on Horizon OS][meta-audio], [Horizon OS audio][meta-audio2]). A
  developer reported finding no such decoder in `MediaCodec` on Quest 3 v78 with no answer
  ([forum][forum]). **Unverified until P1.**
- **Unverified:** whether JOC is rendered as head-tracked objects, or downmixed, by that decoder (P3). If it
  renders, JOC films are object audio with no work at all. It never covers TrueHD or DTS:X.
- DTS, DTS-HD, TrueHD: not listed by Meta or Android ([platform formats][android-formats]). Assume no
  decoder (P1).
- **Source:** Media3 extracts these tracks but has no decoder for them by itself. `DefaultTrackSelector`
  skips a track no renderer supports, so a file whose only audio is TrueHD or DTS is expected to **play
  silently with no error**. `PlaybackSession.java` checks nothing. This is the worst current fidelity bug. P2.
- **Doc:** platform FLAC is only guaranteed mono/stereo, without dither for 24-bit
  ([platform formats][android-formats]). Multichannel FLAC (and the object FLAC groups) needs our own
  decoder or the Media3 `decoder_flac` (libFLAC) extension.
- **Media3 FFmpeg extension** ([module README][ffmpeg-ext]): not on Maven, built by us; decoders include
  `vorbis opus flac alac pcm mp3 aac ac3 eac3 dca (DTS, DTS-HD) truehd mlp`. Wrapper is Apache-2.0, FFmpeg
  is LGPL 2.1+ when built as ours is (no `--enable-gpl`). Its **video** renderer is a stub (**Source:**
  "not yet functional"), so it adds no video codecs. Prebuilt wrappers (`nextlib`,
  `jellyfin-androidx-media`) are GPL-3.0: don't use them in an MIT app.

### 3.4 Alternative engines

| Engine | Licence | Gains | Costs |
|---|---|---|---|
| Media3 + our extensions (recommended) | Apache-2.0 + what we add | Fits the existing `PlaybackSession`, Smooth Motion interposer, HLS, offline | Each gap needs its own work |
| libVLC | LGPL 2.x ([vlc-android README][vlc]); app itself GPL | Widest containers and codecs, software video decode, ASS | A second player: clock, surfaces, captions, object audio and interposer all redone; APK size |
| libmpv | GPL 2+ by default; LGPL only with `-Dgpl=false` and care ([Copyright][mpv]) | libplacebo tone mapping, libass, widest formats | As libVLC, plus GPL risk |
| Server transcode (Jellyfin/Stash) | — | Zero APK cost, any input | Needs the server; loses quality unless video is copied |

Recommendation: stay on Media3, close gaps individually, use the server for exotic containers, and only
reconsider libVLC if probe P7 shows files the user actually has that neither can open.

Helpful parts: libass (ISC), packaged for Media3 as `libass-android` (MIT, its text shaping pulls in
LGPL FriBidi), libplacebo (LGPL 2.1) as a tone-mapping reference, Oboe (Apache-2.0).

### 3.5 Picture: refresh rate, HDR, colour

- **Doc:** refresh rates ([mobile refresh rates][refresh]): Quest 2 72/80/90/120; Quest 3
  72/80/90/96/100/120 (96/100 need extra manifest and OpenXR declarations); Quest 3S 72/80/90/120 (96/100
  depend on the display). 72, 96 and 120 are multiples of 24.
- **Doc:** the app's Spatial SDK 0.14.0 has `setPreferredDisplayRate`, `requestExactDisplayRate`,
  `getConfirmedFrameRate` and an experimental `setColorSpace` ([Scene API][scene]). The app calls none.
- **Doc:** `Surface.setFrameRate` is a hint the system may ignore ([frame rate][framerate]). Media3's default strategy (source) calls it
  only for seamless switches. Whether Horizon OS honours it for a 2D panel is **unverified** (P4).
- **HDR output:** no Meta document found states that the panels show HDR. Plan for an SDR panel;
  `Display.getHdrCapabilities` decides (P5). The app's existing AI HDR path already requires `isHdr` and a
  BT.2020 PQ 10-bit surface.
- **Tone mapping:** `KEY_COLOR_TRANSFER_REQUEST` (API 31+) asks a decoder to tone map to SDR, and a component
  may refuse (value 0) ([MediaFormat][mediaformat]). Where we own the GL path (Smooth Motion, AI 3D) we
  tone map ourselves (10-bit in, BT.2390-style curve, explicit BT.709/P3 out). HDR must not pass through an
  8-bit `SurfaceTexture` copy (P6).
- **DV:** profile 8 has an HDR10-compatible base layer. Profile 5 does not: without the OS decoder, only a
  server conversion (the plugin already makes HDR10 tiers) or, sideload only, applying the RPU ourselves.
- **Colour:** Meta documents Rec.709 as Quest 2's default colour space ([colour spaces][colorspace]); Quest
  3 native primaries are not stated. Set it explicitly and verify, but claim no calibration.

### 3.6 Sound output

- **Doc:** Horizon OS output is 48 kHz ([platform audio][platform-audio]). 44.1 kHz is resampled.
- **Doc:** bit-perfect mixing is an optional Android 14 feature for **USB** DACs only
  ([AOSP][bitperfect]). Built-in speakers are never bit perfect. Whether a Quest USB DAC supports it is
  unverified (P3).
- **Head tracking:** the app gets head pose only in the immersive (Spatial SDK / OpenXR) presentation. A 2D
  window gets head-locked binaural, or whatever the system does to a panel's audio (P3).
- Binaural output must ask not to be spatialized again:
  `setSpatializationBehavior(NEVER)` and `setIsContentSpatialized(true)`
  ([AudioAttributes][audioattr]; the AAudio equivalents are in the NDK header). Whether Horizon honours it is
  unverified (P3).

## 4. Object audio on Quest

### 4.1 What ports

| Piece | Portable? |
|---|---|
| Plugin server, `scene.json`, events, FLAC groups, AOB1 bundle (mono AAC/Opus, 100 ms pre-roll), video segments and picture tiers | As is. The README already names a Quest as an Opus bundle client |
| `AtmosScene`, `AtmosElementTrack` (keyframes and ramps), AOB1 parser, `FilmAudioGovernor` rules | Logic yes; today they sit in `RAVEFilm` files importing AudioToolbox, RealityKit or `os`. Move to a portable RAVESDK target (`RAVEMediaCore` or a new one inside RAVESDK), coordinated with the Quest data layer |
| Room mapping | Portable maths: listener space = (x·halfWidth, z·height, −y·halfDepth), half width 2 m, half depth 2.5 m, height 1.6 m, radius ≥ 0.6 m, no distance rolloff, no directivity, LFE head-locked |
| RealityKit/PHASE rendering, AudioToolbox decode, `vDSP` time stretch, `RealityKit` reverb | No. Rewrite in C++ |

The server sends **position and gain only** (no object size, snap or divergence), and the "lossless" groups
are 16-bit dithered. Both limits are the same on Apple today.

### 4.2 Renderer options

| Option | Licence | Verdict |
|---|---|---|
| **Oboe/AAudio callback + Steam Audio binaural** (C API, custom SOFA HRTFs) | Apache-2.0 + Apache-2.0; [Steam Audio][steam] 4.8.1 | **Recommended.** One callback mixes every element, so they stay sample locked |
| Own HRTF convolver + SADIE II HRTFs | Data Apache-2.0 ([SADIE II][sadie]) | Fallback if Steam Audio's cost or sound disappoints |
| Meta Spatial SDK `SceneAudioPlayer` | Meta | No: plays local mono `.wav`/`.ogg` assets, no streamed PCM ([audio][ssdk-audio], [API][sceneplayer]) |
| Meta XR Audio SDK | Oculus SDK licence | No: frozen at v85, built for Unity/Unreal/middleware ([v85][xraudio]) |
| Android `Spatializer` with a channel bed | platform | No for objects: optional per device and takes channels, not moving objects |
| Resonance Audio | Apache-2.0, unmaintained | Not needed |
| OS E-AC-3 JOC decoder | platform | Free for JOC titles if P3 passes |

Data path: Swift core fetches and parses scene/events (never PCM over JSON, per
`hypnos-quest-port.md`) → native code decodes (libopus, libFLAC) on worker threads → AAudio callback
renders elements at their positions relative to the screen anchor and the head pose → stereo float 48 kHz.
MediaCodec is avoided for the streams because dozens of parallel codec instances are unlikely to be
available (**unverified**, P1 reports `maxSupportedInstances`).

Clock: a custom Media3 audio `Renderer` implementing `MediaClock`, reporting the AAudio stream's presented
position (`AAudioStream_getTimestamp`), so ExoPlayer paces the video to the object audio and keeps its
pause/seek/speed handling. This is design, not tested.

### 4.3 First spike (bounded)

Scope: a debug-only activity on Quest 3 (and Quest 2), one film from the **dev** Jellyfin
(`scripts/dev-jellyfin.sh`, object-audio demo clip, never a real server), 60 s looped, immersive player with
a fixed screen. No UI, no governor, no offline, no seeking beyond a restart. It runs with video decoding at
full resolution and a synthetic GPU load standing in for AI 3D.

Pass criteria:

1. **Decode:** FLAC-group PCM is bit identical to the same file decoded by ffmpeg on the Mac; Opus streams
   match after trimming pre-roll, within decoder tolerance (RMS difference reported).
2. **Placement:** golden tests: DAMF positions map to the same listener vectors as
   `FilmPlayer.listenerPosition(ofRoomPoint:)`, ramps included.
3. **Lock:** two elements carrying the same signal at the same position null or sum coherently.
4. **Real time:** 32 elements on Quest 2 and 64 on Quest 3, callback time p99 under 50 % of the buffer
   period, **zero XRuns over 30 minutes**, no video frames dropped by the added load.
5. **Sync:** logged audio/video offset within ±20 ms, plus one check with a camera and microphone on the
   headset (needs a person).
6. **Head tracking:** sources stay with the screen while turning and after recentre; no audible zipper noise.
7. **Thermals:** no throttling status over 30 minutes; battery drain recorded.
8. **Listening:** the user judges front/back and height against the Vision Pro on the same clip.

128 elements is measured and recorded, not required. Fail of 4 → try shorter HRIRs, fewer elements with the
quietest folded into a bed (never silently: say so), or the own convolver.

## 5. Gap table

Effort: S = contained change; M = one subsystem; L = new subsystem with native or server work; XL =
several L's or research.

| Format / feature | Apple today | Quest today | Quest target | Effort |
|---|---|---|---|---|
| TrueHD / E-AC-3 JOC object audio | plugin + RAVEFilm | none | plugin + native renderer | L |
| DTS:X objects | sideload only | none | same renderer, sideload only | S after object audio |
| E-AC-3 JOC through OS | OS | plays if decoder exists (unverified) | verify, route on purpose | S |
| AC-3 / E-AC-3 channel audio | OS | unverified | OS decoder, else server | S |
| TrueHD / DTS-HD MA channel audio | FFmpeg (sideload) | **silent** | FFmpeg extension (sideload); server otherwise | M |
| DTS core | FFmpeg (sideload) | **silent** | same | S after above |
| AAC, Opus, MP3, Vorbis, PCM | OS / FFmpeg | platform | keep; verify multichannel | S |
| Multichannel FLAC, ALAC | OS | unverified | decoder extension | S |
| Unsupported-track honesty | route or message | none | detect, route, tell | S |
| MP4, MKV, WebM, TS | remux / OS | native | native | — |
| MKV with zlib tracks, M2TS | remux handles zlib; M2TS via plugin | fails | patch or server fallback | M |
| AVI, WMV and other old containers | WebKit / Stash | AVI partly, others fail | server fallback with message | S |
| H.264, HEVC, VP9 | yes | yes | yes, capability-checked | — |
| AV1 | where chip has it | Quest 3/3S | route by capability (Quest 2 → server) | S |
| VP8, Hi10P, MPEG-2, VC-1 | sideload VP8, WebKit, server | unverified | probe, else server | S |
| HDR10 / HLG | EDR | decoder-defined | our tone map, or HDR output if P5 says so | L |
| HDR10+ | OS | unverified | as HDR10 unless P6 shows metadata use | S |
| DV profile 8 / 5 / 7 | OS; server P5; sideload 7 | unverified | 8 as HDR10 base; 5 via plugin tier; 7 sideload later | M |
| Frame-rate matching | display criteria | none | set display rate per title | S |
| Colour space | system | default | explicit, verified | S |
| SBS / TB 3D | yes | yes | yes | — |
| MV-HEVC | native | plugin SBS (Mac server only) | native if P6 passes; else SBS | M–L |
| Blu-ray MVC 3D | Vergence/edge264 | none | Vergence Android build (never run on a device) | L |
| VR 180/360/fisheye | own sphere | none found | equirect layers or own mesh; reuse `VideoFormatAnalyzer` | L |
| SRT / VTT | yes | text only | keep | — |
| ASS styling | text | text | libass | M |
| PGS / VobSub | PGS | none (text tracks off) | Media3 parsers rendered in the player | M |
| Equalizer | every path | none | one biquad chain in the audio path | M |
| Time stretch with objects | yes | speed via Media3 | port WSOLA splice sharing | M |
| Offline object audio | film packages | none | after streaming works | M |

## 6. Milestones

Two foundational tracks run side by side and come **before** the roadmap's secondary parity items (library
polish, offline ownership beyond correctness, extra browsing). The roadmap's steps 1 and 2 (session
ownership, typed capability descriptors, unknown formats fail closed) stay prerequisites and belong to the
data-layer work.

**Track A: AV fidelity (this plan)**

- **A0 Probe** (S): one debug screen that dumps §9 to a file on each headset. Nothing below is final until it
  has run on Quest 3 (and Quest 2 if supported).
- **A1 Never silent, never wrong** (M): unsupported-track detection with routing (server converts only the
  audio and copies the video; FFmpeg in sideload); capability-based planning (hand to the planning owner:
  HEVC/AV1 rather than H.264 for HDR, `hevc-rangetype`, copy audio when decodable, never quietly downmix);
  Matroska zlib/M2TS fallback; display-rate matching.
- **A2 Object audio spike** (M), §4.3. Go/no-go on the renderer.
- **A3 Object audio in the player** (L): portable core in RAVESDK, plugin client, governor, seek, pause, speed,
  2D-window binaural, offline later.
- **A4 Lossless and legacy coverage** (L): FFmpeg extension flavour, libass, PGS/VobSub, equalizer.
- **A5 Picture** (L): HDR tone mapping path, DV routing, colour space.
- **A6 Stereo and projection** (L): MV-HEVC or SBS, VR projections, Vergence MVC spike.

A1 and A2 can run at the same time. A3 is the headline feature; do it before A4 to A6.

**Track B: AI 3D** (photos and video), planned in `quest-ai-3d.md`. Shared with Track A, so decide together:

- the decoder → GL texture path (`SmoothMotionRenderer`'s SurfaceTexture): it must keep 10-bit HDR and
  colour metadata, or bypass for HDR titles;
- frame scheduling at the matched display rate;
- **one** CPU/GPU/thermal budget: object audio must pass its spike with depth inference running, and AI 3D
  must be measured with object audio playing;
- one capability probe (A0) and one dev-server test matrix.

## 7. Store and sideload

Repo rules (`CLAUDE.md`): an App Store build does no Dolby processing itself and ships no FFmpeg; user-facing
text never says "Dolby" or "Atmos" (say "object audio"; avoid "Dolby Vision" too, say "HDR").

| | Sideload APK | Possible Meta Horizon Store APK |
|---|---|---|
| AC-3 / E-AC-3 / JOC through the OS decoder | yes | yes |
| Plugin object audio (server decodes; client gets FLAC/Opus) | yes | yes |
| DTS:X (`dtsx` in `objectCodecs`) | yes | **no** |
| FFmpeg decoders (DTS, TrueHD, VP8, Vorbis) | yes, behind a `sideload` product flavour (the `HYPNOS_FFMPEG` equivalent) | **no**: server converts |
| On-device DV processing (RPU) | only behind a second flag (`HYPNOS_DOVI` equivalent) | **no** |
| Media3 FFmpeg, libVLC, mpv | LGPL parts as separate `.so`, build script and source offer published; no GPL libraries | none |

The store flavour is the default and contains no FFmpeg code, not just disabled code. Add a CI check that the
store APK has no `libffmpeg`/`avcodec` library or `dca`/`truehd` symbols. New libraries go into
`THIRD_PARTY_NOTICES.md`. A store submission also needs a legal look at codec patents; this plan makes no
legal claim.

## 8. Risks and honest limits

- **Resolution:** Quest 3 has 25 pixels per degree and Quest 3S 20 ([compare][compare]); Quest 2 is about
  20 (not re-checked). A virtual
  screen 60° wide shows about 1,500 (Quest 3) or 1,200 horizontal pixels: 4K detail cannot be resolved.
- **Contrast and HDR:** all three are LCD ([compare][compare] for 3 and 3S); assume no HDR, deep blacks or reference
  brightness. HDR is tone mapped.
- **Colour:** uncalibrated panels and pancake or Fresnel optics. We can carry metadata correctly; we cannot
  certify what the eye receives.
- **Cadence:** 23.976 on a 72.000 Hz panel repeats one frame about every 42 s. Removing it means speeding
  audio and video up 0.1 %, which means resampling the audio: a user choice, off by default.
- **Sound:** 48 kHz, not bit perfect, open ear speakers with little bass that others hear. Headphones are the
  accurate path. HRTFs are generic, not personalised as Apple's can be.
- **Object fidelity:** position and gain only, decoded by third-party, reverse-engineered decoders on the
  server; object audio needs that server (local files get channel audio).
- **Variance:** decoder set can change with Horizon OS updates, region and model; probe per device and OS
  version and keep the results with the bug reports.
- **Load:** 4K decode, object rendering and AI 3D together may not fit Quest 2. The fallback must be stated to
  the user, not silent.
- **Effort risk:** the portable-core move touches `RAVEFilm`, which Apple apps ship; build all platforms after.

## 9. Probes (need a headset; none has been run)

The A0 screen collects the in-app ones. The adb ones work today.

| ID | Question | How |
|---|---|---|
| P1 | Decoders, profiles, limits | App: `MediaCodecList(ALL_CODECS)`: name, hardware flag, types, `profileLevels`, size/rate ranges, audio `maxInputChannelCount`, `maxSupportedInstances`. adb: `adb shell dumpsys media.player` and `adb shell 'cat /vendor/etc/media_codecs*.xml'` (may be absent) |
| P2 | Silent-track behaviour | Play MKVs whose only audio is TrueHD, DTS, DTS-HD MA, E-AC-3, E-AC-3 JOC, multichannel FLAC; log `Player.getCurrentTracks()` `isTrackSupported` and listen |
| P3 | Output and spatialization | `adb shell dumpsys media.audio_flinger` (rate, format); `AudioTrack.getDirectPlaybackSupport`; `Spatializer.getImmersiveAudioLevel`; play a hard-left tone and a JOC demo in a 2D window and in immersive, turn the head, with the attributes of §3.6 on and off (person listens); USB DAC: `AudioManager.getSupportedMixerAttributes` |
| P4 | Refresh rate | `adb shell dumpsys display` (modes); in immersive, `requestExactDisplayRate(72f)` then `getConfirmedFrameRate()`; from a 2D window, `Surface.setFrameRate(23.976f, FIXED_SOURCE, ALWAYS)` then re-read the display; `adb logcat -s VrApi` for delivered FPS |
| P5 | HDR display | `Display.getHdrCapabilities()`, `Configuration.isScreenHdr`, the PQ surface log line of `SmoothMotionRenderer` |
| P6 | HDR, DV, MV-HEVC decode | Play HDR10, HLG, DV 5 and 8, MV-HEVC samples; log output `MediaFormat` colour keys and track count/views; configure `KEY_COLOR_TRANSFER_REQUEST=SDR` and read back the input format |
| P7 | Containers | MKV with zlib subtitle tracks (`mkvmerge --compression 0:zlib`), ALAC in MKV, M2TS, AVI, Hi10P, VP8, AV1, VC-1: record play / fail / silent |
| P8 | Object audio performance | The §4.3 spike; XRuns from `AAudioStream_getXRunCount` |
| P9 | Region and OS | Record `Build.FINGERPRINT` and locale with every probe result |

Test media: generate with ffmpeg/mkvmerge on the Mac (`testsrc2` video, `-c:a truehd`/`dca -strict -2`,
`-pix_fmt yuv420p10le`, x265 HDR10 parameters) into the dev Jellyfin; DV and MV-HEVC need real samples.

[media-req]: https://developers.meta.com/horizon/documentation/android-apps/media-requirements/
[meta-audio]: https://developers.meta.com/horizon/documentation/android-apps/audio
[meta-audio2]: https://developers.meta.com/horizon/essentials/horizon-os-audio/
[forum]: https://communityforums.atmeta.com/discussions/dev-unity/no-dolby-atmos-decoder-in-mediacodec-on-meta-quest-3-v78/1331125
[browser]: https://developers.meta.com/horizon/documentation/web/browser-video/
[refresh]: https://developers.meta.com/vr/documentation/native/android/mobile-display-refresh-rate/
[scene]: https://developers.meta.com/horizon/reference/spatial-sdk/v0.14.0/com_meta_spatial_runtime_scene/
[ssdk-audio]: https://developers.meta.com/horizon/documentation/spatial-sdk/spatial-sdk-audio/
[sceneplayer]: https://developers.meta.com/vr/reference/spatial-sdk/v0.14.0/com_meta_spatial_runtime_sceneaudioplayer/
[xraudio]: https://developers.meta.com/vr/downloads/package/meta-xr-audio-sdk/85.0/
[platform-audio]: https://developers.meta.com/horizon/documentation/unreal/platform-audio/
[colorspace]: https://developers.meta.com/horizon/documentation/unity/unity-color-space/
[compare]: https://www.meta.com/quest/compare/
[media3]: https://developer.android.com/media/media3/exoplayer/supported-formats
[ffmpeg-ext]: https://github.com/androidx/media/tree/release/libraries/decoder_ffmpeg
[android-formats]: https://developer.android.com/media/platform/supported-formats
[framerate]: https://developer.android.com/media/optimize/performance/frame-rate
[mediaformat]: https://developer.android.com/reference/android/media/MediaFormat#KEY_COLOR_TRANSFER_REQUEST
[audioattr]: https://developer.android.com/reference/android/media/AudioAttributes.Builder
[bitperfect]: https://source.android.com/docs/core/audio/preferred-mixer-attr
[vlc]: https://github.com/videolan/vlc-android#license
[mpv]: https://github.com/mpv-player/mpv/blob/master/Copyright
[steam]: https://github.com/ValveSoftware/steam-audio
[sadie]: https://www.york.ac.uk/sadie-project/database.html
