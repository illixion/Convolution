# Quest AV fidelity plan

Status: research and plan, written 2026-12-22 on branch `quest-av` (base `f965e3f2`). The audio, video and
display probes were then run on one Quest 3 (2026-12-22; Horizon OS SDK 210, Android 14, SXR2230P, en-US).
No app code changed. Quest 2 and 3S are not measured. What is still marked **unverified** needs the named
probe (§9) or a person.

Read with: `quest-parity-roadmap.md` (correctness and ownership work, still a prerequisite) and
`quest-ai-3d.md` (AI 3D, the other foundational track; not covered here).

Evidence labels: **Doc** = vendor or library documentation; **Source** = read in the code (ours or the
library's); **Measured** = on that Quest 3; **Unverified** = needs the named probe.

## Measured on Quest 3: what changes the plan

- **A converted title can run the headset out of memory.** `PlaybackSession` announces every conversion with a
  `Toast`. On this headset the Horizon shell then mirrors the whole logical display for it (12384×8000,
  because `settings get global display_size_forced` reads `240000,8000`; we didn't set that and don't know
  what does), and GPU memory went from 0.8 to 4.4 GB within seconds. The OOM killer took the app both times;
  once `audioserver` also crashed, once the Horizon shell restarted. With the toast replaced by a log line in a
  test copy, GPU memory stayed at 0.9 GB and playback ran. Not tried with the installed app; a headset without
  that display setting may not reproduce it. Fix first: show the message in the player's own UI (A1).
- **TrueHD 7.1 stops after about 7 s.** The server converts it to 24-bit FLAC 7.1 and copies the video, but
  `c2.android.flac.decoder` gets a 32,768-byte input buffer, some frames are about 34 KB, and ExoPlayer raises
  `InsufficientCapacityException` (player error 1004). DTS-HD MA 5.1 → FLAC 5.1 plays. Fix: ask for a larger
  `KEY_MAX_INPUT_SIZE` (A1).
- "A TrueHD or DTS file plays silently" no longer holds: since `306ed6ab` the planner has the server convert it.
- AC-3, E-AC-3 and E-AC-3 JOC have an OS decoder. JOC comes out as 12 channels (7.1.4). Whether Horizon places
  the heights and follows the head needs ears.
- Multichannel FLAC decodes bit exact (the plan assumed mono and stereo only).
- The OS Dolby Vision decoder gave SDR in every configuration tried; the HEVC decoder gives a profile 8.1 base
  layer as HDR10.
- 96 and 100 Hz work from OpenXR although the runtime lists only 72/80/90/120. `Surface.setFrameRate` from a 2D
  panel doesn't change the rate.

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

| Codec | Quest 3 (**Measured**) | Quest 2 / 3S |
|---|---|---|
| H.264 Baseline, Main, High | `c2.qti.avc`, up to 8192, 16 instances | yes (Doc: [media requirements][media-req]) |
| H.264 Hi10P | **no**: the decoder accepts the stream and outputs nothing (`findDecoderForFormat` is null, so check the profile) | unverified, expect none |
| H.264 MVC | stalls after 2 of 48 frames; with NAL types 14, 15, 20 and 24 removed the base view decodes fully | unverified |
| HEVC Main, Main10, HDR10, HDR10+ | `c2.qti.hevc`, up to 8192×8192; 8K Main10 decodes (speed not measured) | unverified |
| VP9 profile 0 and 2 | hardware, up to 7680 | unverified |
| AV1 8 and 10-bit | hardware, up to 8192 | Quest 2 no, 3S yes (Doc: [media requirements][media-req]) |
| VP8, MPEG-4 ASP | software only (`c2.android.*`); 720p decodes | unverified |
| MPEG-2 | no decoder | unverified |
| VC-1 | no decoder listed | unverified |
| `video/dolby-vision` | `c2.dolby.decoder.hevc`, profiles 5 and 8 (no 7, no AV1 DV). Output is BT.709 SDR for both; the vendor key `vendor.dolby.codec.transfer.value` set to `transfer.st2084` or `transfer.sdr.normal` changed nothing, `transfer.hlg` gave no frames on 8.1 | unverified |
| DV 8.1 through `video/hevc` | BT.2020 PQ 10-bit (the HDR10 base layer) | unverified |
| DV 5 through `video/hevc` | decodes, flagged BT.709; profile 5's IPT picture would show wrong colours, so don't route it here (not judged by eye) | — |
| MV-HEVC (both eyes) | `c2.qti.mvhevc.decoder` (`video/x-mvhevc`, which is how the framework extractor labels an Apple spatial `.mov`) and `c2.qti.hevc` both return **one view** per access unit, also with `vendor.qti-ext-multi-view-hevc.value` 1 or 2. Media3 1.5.1 doesn't map the type | unverified |

HEVC, VP9 and AV1 (and the Dolby decoder on 8.1) can output P010, and the surface dataspace carries PQ or HLG. A
`KEY_COLOR_TRANSFER_REQUEST` for SDR is **refused** by the Qualcomm decoders, so tone mapping is ours.

Meta adds that some codecs may be restricted by region, so the app must query `MediaCodecList` at run time
and never assume a table.

### 3.3 Audio decoders

**Measured** on Quest 3 (48 kHz output throughout):

| Format | Decoder | What comes out |
|---|---|---|
| AC-3, E-AC-3 | `c2.dolby.eac3.decoder` (vendor) | 5.1 as 6 discrete channels |
| E-AC-3 JOC | same | **12 channels, 7.1.4** (mask `0xB58FC`), also when declared as plain `audio/eac3`; `KEY_MAX_OUTPUT_CHANNEL_COUNT` 2, 6 or 8 downmixes |
| AAC, Opus, Vorbis, PCM | `c2.android.*` | 8 channels advertised; AAC and Opus 5.1 and 7.1 decode discrete; Opus comes out in Vorbis order (Media3 remaps it) |
| FLAC | `c2.android.flac.decoder` | 5.1 and 7.1, 16 and 24-bit, **bit exact** against ffmpeg (float output keeps 24-bit) |
| TrueHD, DTS, DTS-HD MA, DTS:X | **none** | server, or FFmpeg |
| ALAC | none | server, or an extension |

- Meta's listing of AC-3/E-AC-3 ([Android audio on Horizon OS][meta-audio], [Horizon OS audio][meta-audio2])
  holds on this unit; a developer's report of no decoder on v78 ([forum][forum]) did not reproduce.
- **Unverified:** whether JOC's heights are rendered head tracked or folded down by the system (P3). It never
  covers TrueHD or DTS:X.
- The platform's `MediaExtractor` hands FLAC files to the app already decoded to 16-bit; Media3 uses its own
  extractor.
- **Measured:** the current app has the server convert a track the headset can't decode (video copied) and
  says so. See the two failures above.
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

- **Measured (immersive, OpenXR):** the runtime lists 72, 80, 90 and 120 Hz. Requests for 96, 100 and 144 Hz
  also succeed and VrApi reports frames at those rates; 60 Hz is refused. Meta's documentation says 96/100 need
  extra declarations ([mobile refresh rates][refresh]; our probe had none) and gives Quest 2 72/80/90/120.
  Whether the panel really scans 144 Hz is unknown. 72, 96 and 120 are multiples of 24.
- **Doc:** the app's Spatial SDK 0.14.0 has `setPreferredDisplayRate`, `requestExactDisplayRate`,
  `getConfirmedFrameRate` and an experimental `setColorSpace` ([Scene API][scene]). The app calls none.
- **Measured (2D panel):** `Surface.setFrameRate` (23.976, 72, 90, 120; `FIXED_SOURCE`, `ALWAYS`) is recorded
  by SurfaceFlinger and ignored ([frame rate][framerate] calls it a hint); the screen stays at 72 Hz.
  `preferredDisplayModeId` was not tried.
- **HDR output:** `Display.getHdrCapabilities` lists Dolby Vision, HDR10 and HLG at 500 nits, but
  `Configuration.isScreenHdr` and wide colour gamut are both false. What the panel shows needs eyes; plan for
  SDR. The app's AI HDR path already requires `isHdr` and a BT.2020 PQ 10-bit surface.
- **Tone mapping:** `KEY_COLOR_TRANSFER_REQUEST` ([MediaFormat][mediaformat]) is refused by the decoders that
  give 10-bit, so where we own the GL path (Smooth Motion, AI 3D) we tone map ourselves (10-bit in,
  BT.2390-style curve, explicit BT.709/P3 out). HDR must not pass through an 8-bit `SurfaceTexture` copy.
- **DV:** profile 8 plays as HDR10 through the HEVC decoder, or as SDR through the Dolby one. Profile 5 has no
  HDR10 base: the Dolby decoder (SDR), a server conversion (the plugin's HDR10 tiers) or, sideload only, the RPU
  applied by us.
- **Colour:** OpenXR offers all `XR_FB_color_space` values and reports Rec.709 as the native space; Meta
  documents Rec.709 as Quest 2's default ([colour spaces][colorspace]). Swapchains include RGB10_A2 and
  RGBA16F. Set the space explicitly and claim no calibration.

### 3.6 Sound output

- **Measured:** one output, the built-in speaker, on a 48 kHz stereo path (32-bit MMAP). No direct playback for
  any encoding; creating a passthrough `AudioTrack` for AC-3, E-AC-3, JOC, DTS or TrueHD throws. PCM tracks in
  5.1, 7.1, 5.1.4 and 7.1.4 (and 96 kHz) are accepted. Android's `Spatializer` is unavailable.
- **Measured:** Horizon's own audio service turns spatial audio on for each app by default, and a crash log shows
  it building a spatializer per source from the track's channel mask with a head tracker. So multichannel may
  already be placed and head tracked by the system; **not verified by ear** (P3).
- **Doc:** output is 48 kHz ([platform audio][platform-audio]); 44.1 kHz is resampled.
- **Doc:** bit-perfect mixing is an optional Android 14 feature for **USB** DACs only
  ([AOSP][bitperfect]). Built-in speakers are never bit perfect. Whether a Quest USB DAC supports it is
  unverified (P3).
- **Head tracking:** the app itself gets head pose only in the immersive (Spatial SDK / OpenXR) presentation (P3).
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
| OS E-AC-3 JOC decoder | platform | Outputs 7.1.4 (measured); free for JOC titles if the system renders it well (P3) |

Data path: Swift core fetches and parses scene/events (never PCM over JSON, per
`hypnos-quest-port.md`) → native code decodes (libopus, libFLAC) on worker threads → AAudio callback
renders elements at their positions relative to the screen anchor and the head pose → stereo float 48 kHz.
MediaCodec is avoided for the streams: each audio decoder advertises 32 instances (not stress-tested), fewer than the
64 elements of §4.3 would need.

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

**Built 2026-12-23, not yet run on a headset** (`Quest/README.md`, "Object-audio spike").

- Criteria 1-3 pass on the desktop: FLAC bit identical to ffmpeg (11,520,000 samples of two segments); Opus
  within -101 dBFS RMS of ffmpeg's libopus after the pre-roll; 64 points and 624 ramp states equal to
  RAVEFilm's; two equal elements sum to exactly twice one, opposite ones null to zero.
- Criteria 4-8 need the headset: `Quest/objectaudio/measure.py -s <serial>`, then a person for 6 and 8.

Where building it differed from the text above:

- AAudio is used directly; Oboe adds nothing at minSdk 34.
- The clock is a `NoSampleRenderer` (track type none) rather than an audio renderer. Read in Media3 1.5.1's
  code, not yet seen running: ExoPlayer ends such a renderer's stream at **every period transition**, each
  loop included, then disables and re-enables it, before the old period has played out. So it must report
  ended once its stream is final, a position reset can't be treated as a seek, and play/pause follow
  `isPlaying` instead of the renderer's start and stop.
- The demo has 11 objects and an LFE, so 32, 64 and 128 are copies of them, each decoded again.
- Scene and events are fetched and parsed in Kotlin for the spike; the portable core stays A3's work.
- "A source at the listener's head" goes 0.6 m **up** in `listenerPosition`, not forward.

## 5. Gap table

Effort: S = contained change; M = one subsystem; L = new subsystem with native or server work; XL =
several L's or research.

| Format / feature | Apple today | Quest today | Quest target | Effort |
|---|---|---|---|---|
| TrueHD / E-AC-3 JOC object audio | plugin + RAVEFilm | none | plugin + native renderer | L |
| DTS:X objects | sideload only | none | same renderer, sideload only | S after object audio |
| E-AC-3 JOC through OS | OS | OS decoder, 7.1.4 bed | verify by ear, route on purpose | S |
| AC-3 / E-AC-3 channel audio | OS | OS decoder, 5.1 discrete | keep | — |
| TrueHD / DTS-HD MA channel audio | FFmpeg (sideload) | server FLAC; **7.1 stops after ~7 s** | fix the input buffer; FFmpeg extension (sideload) later | S, then M |
| DTS core | FFmpeg (sideload) | server converts (not run) | same | S after above |
| AAC, Opus, MP3, Vorbis, PCM | OS / FFmpeg | platform | keep; verify multichannel | S |
| Multichannel FLAC | OS | OS decoder, bit exact | fix the input buffer | S |
| ALAC | OS | no decoder | extension or server | S |
| Conversion message | route or message | `Toast`, can OOM the headset | in-player text | S |
| MP4, MKV, WebM, TS | remux / OS | native | native | — |
| MKV with zlib tracks, M2TS | remux handles zlib; M2TS via plugin | fails | patch or server fallback | M |
| AVI, WMV and other old containers | WebKit / Stash | AVI partly, others fail | server fallback with message | S |
| H.264, HEVC, VP9 | yes | yes | yes, capability-checked | — |
| AV1 | where chip has it | Quest 3/3S | route by capability (Quest 2 → server) | S |
| VP8, Hi10P, MPEG-2, VC-1 | sideload VP8, WebKit, server | VP8 software; Hi10P, MPEG-2, VC-1 none | route by profile to the server | S |
| HDR10 / HLG | EDR | decodes PQ/HLG; no decoder tone map | our tone map, or HDR output if P5 says so | L |
| HDR10+ | OS | decoder lists the profile; not tried | as HDR10 unless shown to be used | S |
| DV profile 8 / 5 / 7 | OS; server P5; sideload 7 | OS decoder gives SDR; no profile 7 | 8 as HDR10 base; 5 SDR or plugin tier; 7 sideload later | M |
| Frame-rate matching | display criteria | none | set display rate per title (immersive only) | S |
| Colour space | system | default | explicit, verified | S |
| SBS / TB 3D | yes | yes | yes | — |
| MV-HEVC | native | plugin SBS (Mac server only) | SBS; native only if a second view can be had | M–L |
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

- **A0 Probe** (S): done on Quest 3 with a throwaway app (§9); still wanted as an in-app debug screen, and on
  Quest 2 if supported.
- **A1 Never silent, never wrong** (M): first the two failures measured above (message in the player's UI, larger
  audio input buffer); then unsupported-track detection with routing (server converts only the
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
- **System memory:** a `Toast` from a panel app can allocate about 3.6 GB on a headset with a very large forced
  display size (measured once, see above). Keep player messages in our own UI.
- **Variance:** decoder set can change with Horizon OS updates, region and model; probe per device and OS
  version and keep the results with the bug reports.
- **Load:** 4K decode, object rendering and AI 3D together may not fit Quest 2. The fallback must be stated to
  the user, not silent.
- **Effort risk:** the portable-core move touches `RAVEFilm`, which Apple apps ship; build all platforms after.

## 9. Probes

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

### Results (Quest 3, 2026-12-22)

| ID | Result |
|---|---|
| P1 | Done: §3.2, §3.3 |
| P2 | Done for DTS-only and TrueHD-only with the current code, on the dev Jellyfin, in a copy of the app under another application id with the toast replaced by a log line. DTS-HD MA 5.1: video copied, audio FLAC 5.1, plays, `AudioTrack` 5.1. TrueHD 7.1: FLAC 7.1 24-bit, `AudioTrack` 7.1, stops at 8.6 s. E-AC-3, JOC and FLAC-only files not run |
| P3 | Formats and spatializer only (§3.6). Listening not done; USB DAC not tested |
| P4 | Done: §3.5 |
| P5 | Capabilities read (§3.5); the picture itself not judged |
| P6 | Decode done (§3.2); how HDR and DV look not judged |
| P7, P8 | Not run |
| P9 | `oculus/eureka/eureka:14/UP1A.231005.007.A1/53145330026600520:user/…release-keys`, SDK 34, en-US |

Still needs a person: listening (placement and heights for 5.1, 7.1 and JOC, head turns in a panel and
immersive); HDR and DV appearance; A/V sync; whether the installed app shows the toast memory failure; where
`display_size_forced` comes from; a Quest 2 or 3S.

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
