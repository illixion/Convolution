# Quest AI 3D plan (photos and video)

Status: 2026-12-23. **M1 and M3 are built** (see [Photo depth in the app](#photo-depth-in-the-app)); they ran in
the Meta Spatial Simulator but not on a headset yet. The whole video chain was benchmarked on a Quest 3 on
2026-12-23 ([Video chain benchmark](#video-chain-benchmark)). Measured on a Quest 3 (SXR2230P, build 53145330026600520) and an M2 Max Mac. No Quest 2 or
3S was available. The user decided the same day that the app hosts no model files (see Model files) and that
about 30 % battery an hour is acceptable for now. Read with [quest-av-fidelity.md](quest-av-fidelity.md) (track A),
[quest-ui-redesign.md](quest-ui-redesign.md) §6, [analysis-workers.md](analysis-workers.md) and
`.claude/rules/hypnos-ai-3d-video.md` (the Apple behaviour this follows).

AI 3D is a foundational feature. The order for photos and for video is: depth on the headset where it passes
measured criteria, otherwise from the analysis computer. The app picks per device and says which is in use.
There is no third way: **real depth or flat 2D**, never a heuristic warp.

## Decisions

| Topic | Decision |
|---|---|
| Photos | **On device**, LiteRT 2.5.0 `CompiledModel` on the GPU, Depth Anything V2 Small. 0.17 s of inference a photo on Quest 3. The shipped CPU path took 6.4 s, loading the model for each photo. |
| Video, now | **Analysis computer** (`ai-3d-depth` tracks). The coordinator, workers, chunk reader and warp shader already exist. |
| Video, on device | **Not in the first release.** Throughput is there only at 392×224 with little margin. One design could pass (below); it needs a spike in the real player. |
| NPU | **Unavailable.** SELinux denies `untrusted_app` any read of the DSP device (`avc: denied { read } … vendor_qdsp_device`), so QNN HTP cannot work from a sideloaded app. Store apps normally run in the same domain, so the same is expected there (not tested). |
| Model | Depth Anything V2 **Small only** (Apache-2.0). |
| Model files | **We host none.** The headset downloads the official weights from Hugging Face (pinned) and builds its model files itself, once. Proven on the Mac and on Quest 3. |
| Power | About 30 % an hour is fine for now; assume the headset is plugged in while watching and optimise later. Battery drain does not gate on-device video. |

## What was measured

### GPU depth on Quest 3 (LiteRT 2.5.0, default precision, 20 runs, includes tensor upload and read-back)

| Model and input | p50 | Correlation with PyTorch | Mean error |
|---|---|---|---|
| Our export, 392×224 | 32 ms | 0.9998 | 0.34 % |
| Our export, 518×294 | 59–61 ms | 0.9999 | 0.32 % |
| Our export, 686×518 | 180 ms | 0.9998 | 0.33 % |
| `litert-community` export (the one the app ships), 686×518 | 171 ms | 0.9998 | 0.31 % |
| Our export, 518×294, FP32 | 122 ms | 1.0000 | 0.00 % |
| Same models on the CPU (LiteRT defaults) | 1.0 s / 2.2 s / 6.7 s | 1.0000 | 0.00 % |

Error is after a least-squares scale and shift, as a share of the depth range, on one COCO test photo. The default
precision is evidently FP16 (twice as fast as FP32). Model load is 2.2–2.9 s the first time and about 0.27 s once
the GPU program cache exists. GPU memory use was not measured.

### Sustained, beside a stereo warp

The warp is the app's `depth_warp` shaders drawn for both eyes (769×433 mesh, 1440×810 per eye) into an offscreen
target. Video decode, the Spatial SDK compositor and audio were **not** running.

| Depth | Warp | Priority | Depth maps/s | Inference p50 | Warp p50, late frames | Length |
|---|---|---|---|---|---|---|
| none | 72 Hz | — | — | — | 10.4 ms, 0 | 1.5 min |
| 392×224, paced 30/s (never reached) | 72 Hz | low | 13.8 | 71 ms | 6.6 ms, 0 | 5 min |
| 392×224, flat out | 72 Hz | default | 25.5 | 39 ms | **39.5 ms, all late** (26 fps) | 2 min |
| 392×224, paced 24/s | 24 Hz | low | 23.4 (short of 24) | 42 ms | 6.0 ms, 0 | 1.5 min |
| 392×224, paced 24/s | 24 Hz | default | 24.0 | 34 ms | 27 ms, 0 | 1 min |
| 518×294, paced 12/s | 24 Hz | low | 12.0 | 83 ms | 7.5 ms, 0 | 1.5 min |
| 518×294, flat out | none | low | 14.8 | 67 ms | — | 5 min |

- Inference at default GPU priority starves a 72 Hz renderer, because the draw waits for the whole inference.
  **Always create the model with `GpuOptions.Priority.LOW`** unless the renderer draws at video rate and the warp
  delay has been checked.
- A video renderer redraws once per video frame, so the 24 Hz rows are the realistic ones.
- Thermals over about 25 minutes of probing: thermal status stayed 0, `getThermalHeadroom` went from 0.50 to 0.68
  (1.0 is severe throttling), battery temperature went from 36 to 48 °C, and the charge fell from 98 % to 82 %
  **while on mains power** (charger unknown).

### Why the earlier GPU attempts failed, and what fixed it

The app used the legacy TFLite 2.16.1 GPU delegate, which rejects the ViT's 3-D tensors
(`CONCATENATION: Expected a 4D tensor … got 1x1x384`; the Qualcomm export: `Unrecognized Write selector`).
LiteRT 2.x's GPU accelerator runs **both unmodified exports correctly** (checked on Metal; the community one also
on Adreno). So photos need a runtime change, not a new model.

Our own `litert-torch` export gives any input size. Three traps, all handled in
`scripts/quest-depth-probe/convert/export.py`:

1. Run-time position-embedding interpolation and the attention mask need `GATHER_ND` and `BROADCAST_TO`, which the
   GPU accelerator does not support. Precompute both.
2. **LayerScale as a separate multiply can be computed wrongly by a GPU and return a garbage depth map with no
   error** (correlation 0.1–0.5 with LiteRT 2.3.0 on Metal; Quest 3's Adreno with LiteRT 2.5.0 computes it
   correctly). Fold it into the preceding linear layer.
3. The stock LayerNorm lowering goes through 1-D tensors and is 1.5× slower on the GPU. Keep it 3-D.

Also: `jax` must be 0.8.x when converting.

Trap 2 is why the app must **check its depth output, not only that the delegate accepted the model** (see M1).

### Other runtimes

Not needed, since LiteRT's GPU path works, and none was tested on the headset:

- **QNN / ONNX Runtime QNN:** needs the DSP, which is denied (above).
- **NNAPI:** deprecated since Android 15 ([migration guide](https://developer.android.com/ndk/guides/neuralnetworks/migration-guide)).
- **ExecuTorch Vulkan** ([backend](https://docs.pytorch.org/executorch/0.6/backends-vulkan.html)) and **ncnn Vulkan:**
  possible second GPU paths; ViT operator coverage and Adreno speed are unknown. Revisit only if M4 is close to
  passing and LiteRT is the limit.

### Licences (model cards and repositories, checked 2026-12-22)

| Model | Licence | Store build |
|---|---|---|
| Depth Anything V2 Small | Apache-2.0 | yes (used) |
| Depth Anything V2 Base, Video Depth Anything Base | CC-BY-NC-4.0 | **no** |
| Depth Anything 3 Small / Base, Video Depth Anything Small | Apache-2.0 | yes, untested |
| MiDaS | MIT | yes, untested |
| Distill-Any-Depth | Apache-2.0 / MIT tags | review its teacher data first |
| Apple Depth Pro | apple-amlr | **no** |

The LiteRT runtime is Apache-2.0. Models stay out of git.

## Model files

The app ships no weights and we publish none. On first use of AI 3D:

1. Download `model.safetensors` (99,173,660 bytes) from
   `huggingface.co/depth-anything/Depth-Anything-V2-Small-hf`, revision
   `5426e4f0f36572d16453bbda7a8389317b1bef99`, SHA-256
   `3152477ce0d8d6978d76b995120de97cb5b928701fd0f817769f59e249a16b70`. Pin all three in the app. (Apple's
   `DepthModelManager` follows `main` and takes the hash from Hugging Face's listing at download time; pinning
   is stricter.)
2. Build the `.tflite` for the input size needed: a **skeleton** in the APK is that model with its weight ranges
   cut out, plus one line per range saying how to make it from the weights (copy, convolution layout, the
   LayerScale and attention-scale multiplications, and the resized position table).
   `Quest/depth`'s `DepthModelBuilder.java` fills it in. The result must match the SHA-256 the skeleton names, which
   is the exporter's own file, or nothing is written.
3. Load it on the GPU and run the **self-test**: a picture drawn in code, whose PyTorch depth (16×16 block means)
   is in the skeleton. Accept a correlation of 0.999 or better; otherwise use the CPU.

A skeleton is 581 KB (about 44 KB compressed) and there are four: 392×224, 518×294, 686×518, 518×686. They are
committed under `Quest/depth/src/main/assets/depth-skeletons/`, hold no weights, and are remade with
`convert/make_skeletons.py` when `export.py` or its pinned libraries change (`convert/make.sh` fails when they
are stale). A new input size is another skeleton, not another download.

**Measured.** On the Mac, all four built files are byte-identical to the exporter's (about 0.25 s each), agree with
PyTorch on CPU and Metal (correlation ≥ 0.99998) and pass the self-test; a flipped byte or a short weights file is
refused; and the self-test scores **0.54** on the model the Mac GPU computes wrongly (1.00 on its CPU, so only a
run on the accelerator in use finds it). On Quest 3:

| Size | Build | First GPU load | Cached load | Self-test |
|---|---|---|---|---|
| 392×224 | 1.4 s (first in the process) | 3.0 s | 0.45 s | 0.99992 |
| 518×294 | 0.59 s | 3.0 s | 0.53 s | 0.99992 |
| 518×686 | 0.60 s | 2.7 s | 0.55 s | 0.99988 |
| 686×518 | 0.59 s | 2.7 s | 0.45 s | 0.99983 |

The download itself was not exercised on the headset (the probe has no network access; the same file was pushed
over adb). Rebuilding is cheap, so built files can live in the cache directory; the weights stay in app storage.

**Not chosen.** LiteRT's input resize: the shipped export has static shapes and a fixed position table, and
resizing it fails (tried with the interpreter on the Mac). Rewriting that third-party file's shapes on the device:
nothing to check the result against. Publishing converted files: unnecessary. If the upstream repository ever
disappears, the fallback is our own copy on Hugging Face (Apache-2.0 allows it, with the licence text).

## Video chain benchmark

`scripts/quest-ai3d-bench/run.sh` (2026-12-23, Quest 3) measures the chain a player would run: MediaCodec decodes
an HEVC clip into a SurfaceTexture, the frame is copied into an RGBA texture, shrunk and read back for the model,
Depth Anything V2 Small runs on LiteRT's GPU at low priority, and at each frame's display time the app's
`DepthWarpPass` draws both eyes (side by side at the source size, or capped at 1080 lines) into the window.
Frames are paced like a player: the decoder hands each one over a **lead** before its display time (Media3: 50 ms).
A configuration **holds** when no more than 1 % of frames are drawn with depth two or more frames old (one old is
allowed), none are skipped and the eyes finish within two 72 Hz refreshes.

**Alone** (GPU, upload and read-back, low / default priority): 280×154 22 / 21 ms, 392×224 37 / 33 ms,
518×294 69 / 61 ms, 686×518 212 / 186 ms; all correlate ≥ 0.9996 with PyTorch. Decode to texture runs at over
100 fps even at 2160p, so the decoder is never the limit. In the chain, inference slows: 392×224 takes 48–57 ms
at 24–30 fps and 80 ms or more at 60 fps.

**What holds** (12 s runs, 100 ms lead; "✓ 50" also holds at Media3's 50 ms, "✓ 100" needs that much lead):

| source and fps | 280×154 every frame | 280×154 every other | 392×224 every frame | 392×224 every other | 518×294 |
|---|---|---|---|---|---|
| 720p24 | ✓ 50 | ✓ 50 | ✓ 75 | ✓ 75 | ✗ |
| 720p30 | ✓ 50 | ✓ 75 | ✓ 100 | ✓ 75 | ✗ |
| 720p60 | ✗ | ✗ | ✗ | ✗ | ✗ |
| 1080p24 | ✓ 50 | ✓ 50 | ✓ 100 | ✓ 75 | ✗ |
| 1080p30 | ✓ 50 | ✓ 75 | ✓ 100 | ✓ 75 | ✗ |
| 1080p60 | ✗ | ✗ | ✗ | ✗ | ✗ |
| 1440p24 | ✓ 50 | ✓ 75 | ✓ 100 | ✓ 75 | ✗ |
| 1440p30 | ✓ 75 | ✓ 75 | ✓ 150 | ✓ 100 | ✗ |
| 1440p60 | ✗ | ✗ | ✗ | ✗ | ✗ |
| 2160p24 | ✓ 50 | ✓ 50 | ✓ 100 | ✓ 100 | ✗ |
| 2160p30 | ✓ 75 | ✓ 75 | ✗ | ✗ | ✗ |
| 2160p60 | ✗ | ✗ | ✗ | ✗ | ✗ |

With the eyes capped at 1080 lines:

| source, eye capped at 1080 lines | 392×224 every | 392×224 every other |
|---|---|---|
| 1440p24 | ✓ 100 | ✓ 75 |
| 1440p30 | ~ 150 | ✓ 75 |
| 1440p60 | ✗ | ✗ |
| 2160p24 | ✓ 100 | ✓ 75 |
| 2160p30 | ✓ 100 | ✓ 100 |
| 2160p60 | ✗ | ✗ |

(✗ fails, ~ marginal. The lead needed is worked out by replaying each map's delay after its frame arrived at
shorter leads; two runs at a real 50 ms lead agreed with it.)

**Sustained** (lead 100 ms, plugged in, whole-run figures):

| run | length | result |
|---|---|---|
| 1080p30, 392×224 every other frame | 30 min | 15 maps/s; 1.8 % stale. 168 of 179 ten-second windows had 1 % or less; four spells of 10–60 s (up to 47 %) when inference slowed from 54 to 63 ms |
| 2160p24, 392×224 every other frame | 10 min | 5.9 % stale, from one 70 s spell at 81 ms inference; needs a 150 ms lead |
| 1080p24, 280×154 every frame, 50 ms lead | 10 min | no stale frame, 24 maps/s, maps ready 39 ms (p99) after the frame |

Thermal status stayed 0, headroom 0.69–0.73 (1.0 is severe throttling), battery 46–50 °C. The slow spells are not
thermal; their cause is unknown.

**Findings.**

- **60 fps does not work** at any size, and **518×294 does not work** at any rate.
- **With Media3's 50 ms lead only 280×154 works** (24 fps, and some 30 fps). 392×224 needs a player that holds
  decoded frames about 100 ms (150 ms to ride out slow spells) and delays the audio to match.
- **Low GPU priority is required.** At default priority, half the warps finished after their refresh.
- The compositor alone keeps the GPU about 35 % busy, and the chain runs it at 80–90 % at 640 MHz.
- 2160p30 works at 392×224 only with the eyes capped at 1080 lines. Each eye's display is 2064×2208, so a
  1920×1080 eye loses little.

**Limits.** The headset reported itself mounted throughout, but nobody watched the picture, so this is neither worn
use nor a resting headset. It is not the real player: raw MediaCodec instead of Media3, no server, audio,
captions or UI, and a flat side-by-side picture in a 2D panel rather than the stereo Home window or the Spatial SDK
scene, whose GPU clocks may differ. The clips are synthetic 8-bit HEVC (no HDR, H.264 or real film), so depth
quality was not judged; maps are scaled per frame rather than anchored per shot, with no cut detection; the frame
reaches the model through `glReadPixels` and a float tensor (no zero-copy path tried). Matrix runs were short and
back to back. Battery drain and unplugged behaviour were not measured. 3S was not measured (Quest 2: next section).

## Video chain on Quest 2 (2026-12-23)

The same script, unchanged, full run (`20261223-020659`), headset on mains and reporting mounted. **No configuration with
depth holds, at any resolution or frame rate**, not even 280×154 on 720p/1080p24.

| depth input | inference alone | inside the chain | maps/s |
|---|---|---|---|
| 280×154 | 75 ms | 88–100 ms | about 10 |
| 392×224 | 143 ms | 155–177 ms | 5–6 |
| 518×294 | 257 ms | 275–304 ms | about 3 |

Decode and the warp without depth are fine (every "none" row holds up to 2160p30). With depth running, frames are also
skipped (19 % or more in the rows checked), so the picture stutters and not only the depth. Thermal status stayed 0. Depth
for every third frame or rarer was not tested. Conclusion: no on-device video AI 3D on Quest 2; use the analysis computer (M2).

## Go / no-go criteria

Measured per headset model. A model that has not been measured uses the analysis computer for video, and for
photos tries the GPU and keeps it only if the self-test passes.

**Photos on device:** the GPU self-test passes (correlation ≥ 0.999 with the stored expected map), a photo takes
≤ 1 s after load, and load takes ≤ 5 s. **Quest 3: go.** Quest 2: run the probe. Qualcomm quotes up to 2.5× the
GPU performance for XR2 Gen 2 over Gen 1 ([platform page](https://www.qualcomm.com/xr-vr-ar/products/vr-mr-series/snapdragon-xr2-gen-2-platform)),
so about 0.45 s at 686×518 is the expectation, not a measurement.

**Video on device**, all of these in the real player (decode, compositor, UI, object audio if the title has it),
plugged in (the assumed use, and the warmer case), for 30 minutes:

1. Every shown frame's depth is at most one source frame old, and the first frame of a shot has its own map.
2. No late warp frames and no dropped video frames.
3. Thermal status ≤ light, headroom < 0.9, no audio underruns.
Battery drain and temperature are recorded, not gates: about 30 % an hour is accepted for now.

**Quest 3 today: not passed yet.** The [benchmark](#video-chain-benchmark) says the every-other-frame design
below holds at 24 and 30 fps only with about 100 ms of lead, and still had slow spells over half an hour; 60 fps is
out of reach. Criteria 1–3 need the real player. Battery is not the obstacle. **Quest 2: no-go expected** (32 ms
becomes about 80 ms), to be confirmed with `scripts/quest-ai3d-bench/run.sh`.

**On-device pre-processing** of a download is not worth building: at 518×294 and 14.8 maps/s a two-hour 24 fps
film takes 3.2 hours and drains the battery, and `vergence convert` on a computer already does it.

## How the app chooses, and says so

`data/Playback.kt` already has `DepthSource { OnDevice, AnalysisComputer }` and `AI3DState`; the UI contract is
`Ai3dUi` (UI spec §6). The AI 3D code owns the choice:

| | First | Then | Then |
|---|---|---|---|
| Photo | GPU on device (self-test passed) | CPU on device: real depth, slow, with progress | flat 2D with the reason |
| Video | on device, only on a model that passed the video criteria | analysis computer with depth for this title | flat 2D with the reason |

The control shows the source in words: "AI 3D: on this headset" or "AI 3D: from <computer name>". It never says
AI 3D while the picture is flat. Photos never leave the headset on the on-device path. A photo depth route on the
analysis computer does not exist and is not planned unless a headset fails the photo criteria.

## Photo depth in the app

Built (2026-12-22, M1 and M3):

- **`Quest/depth`**, a Java-only Android library with `implementation` LiteRT 2.5.0 and `litert-gpu`, so no
  LiteRT type reaches the app's Kotlin. It holds the builder and the four skeletons, `DepthShape` (input
  size by picture shape, letterbox, depth back without the padding), `DepthDownload` (pinned weights),
  `DepthSelection` (GPU, else CPU, by self-test) and `DepthModel` (the LiteRT wrapper: GPU at low priority
  with its program cache, or the CPU with four threads). JVM tests:
  `./gradlew -p Quest :depth:testDebugUnitTest`; with `DEPTH_WEIGHTS=…/model.safetensors` they also build
  every size from the official weights.
- **`PhotoDepth.kt`** downloads, builds (into the cache directory, rebuilt if purged), self-tests (once per
  model, app version and OS build; a GPU that computes wrongly is remembered, one that fails to load is tried
  again next time) and keeps one model loaded on its own thread. It deletes the community export the app used
  before. TensorFlow Lite 2.16.1 is gone.
- The download keeps going when the person moves to another photo. A failed one is retried by choosing AI 3D
  again; damaged weights are deleted and offered again.
- A DEBUG build downloads from the address in `files/ai3d/model-url` when that file exists (a copy of the same
  file on a local server, for simulator tests); size and checksum still apply.
- In the simulator (2026-12-22, the debug APK): download, build and self-test (correlation 0.9999999999995) of all
  three photo sizes (build 0.4 to 0.8 s), depth in 1.1 to 2.4 s on the CPU, a stereo frame, the cache on going
  back, and the failed-download message. Its GPU cannot compile the model (no OpenCL, and its OpenGL reports a
  0-byte allocation limit), so this exercised the CPU fallback only. LiteRT does load and register
  `libLiteRtClGlAccelerator.so` from the APK with native libraries left unextracted, so the app needs no legacy
  packaging.

### API for screens

All in `com.illixion.convolution` (`internal`). The viewer uses it already through `ViewerImage`.

```kotlin
PhotoDepth.installed(context): Boolean                 // weights downloaded (else offer the download: NeedsModel)
PhotoDepth.availability(context): AI3DState            // Off, or Unavailable(ModelNotInstalled)
PhotoDepth.open(): Closeable                           // hold while a viewer or slideshow shows 3D
suspend PhotoDepth.estimate(context, bitmap,
    onProgress: (AI3DState.Preparing) -> Unit): PhotoDepthMap   // throws PhotoDepthUnavailable(reason)
StereoPhoto(bitmap, map, visible) { rendered -> }      // the stereo view; claim 3D only after rendered == true
suspend PhotoDepth.install(context, onProgress)        // download only (Settings › AI Features)
suspend PhotoDepth.remove(context)                     // delete model files
PhotoDepth.MODEL_BYTES, PhotoDepth.MODEL_CREDIT
```

- `PhotoDepthMap` is the photo's shape (no letterbox), 255 nearest, and says `processor` (GPU or CPU; CPU is
  several times slower, so a UI may say so).
- Progress steps: `DownloadingModel` (with a fraction), `LoadingModel`, `EstimatingDepth`. `ai3dUi(state, wanted)`
  turns them into the control's state.
- Reasons: `ModelNotInstalled`, `DownloadFailed`, `NotEnoughSpace`, `Failed`. Never show 3D for any of them.
  `HeadsetSoftware` (Horizon SDK below 207) stays the viewer's own check (`WindowStereo.supported()`).
- Slideshows prepare ahead by calling `estimate` for the next picture; recent maps are cached (12).
- The viewer still has to: offer download progress and cancel/delete in Settings, and say "processor" when
  the CPU is used, if it wants to.

## Milestones

### M1: photos on the GPU (small)

**Built; the headset run is what is left.**

- New module `Quest/depth`, an Android library in **Java only**, with `implementation`
  `com.google.ai.edge.litert:litert:2.5.0` and `litert-gpu:2.5.0`. LiteRT 2.5.0 carries Kotlin 2.4 metadata and
  the app's Kotlin 2.1.0 refuses it even when no Kotlin file names a LiteRT class; a Java module behind
  `implementation` builds with 2.1.0 (checked). Upgrading Kotlin and the Compose plugin to 2.3+ is the other way.
  The three native libraries add about 10.6 MB uncompressed, and replace TFLite 2.16.1.
- Move `DepthModelBuilder.java` and the skeletons into the module (and point `run.sh` and `hosttest.py` there).
- `PhotoDepth` downloads the official weights instead of the community export (see Model files), builds 686×518,
  and deletes the old downloaded model.
- Self-test after each build and once per app version and OS build. Fail → CPU, and log it.
- Keep **one** compiled model for as long as a viewer or slideshow is open, and keep the GPU program cache
  (`serializationDir`, `modelCacheKey` = model name, `serializeProgramCache`). Give the CPU fallback four threads;
  LiteRT's defaults took 6.7 s.
- Show download and first-load progress: about 99 MB once, then some 4 s for the first model.
- Credit the model and its Apache-2.0 licence in the app.
- Done when: unit test for the self-test maths, debug build, and a headset run showing download, build, GPU and
  about 0.2 s.

### M2: video AI 3D from the analysis computer (medium)

Wiring, in order (names as on `main` at 1840a294):

1. **Request.** `PlaybackSession.requestAnalysis()`: for a mono title that is not `spatialVideo` and not HLS, with AI
   3D wanted, open an `AnalysisTrackStream` for `CoordinatorClient.AI_3D_DEPTH` instead of `SMOOTH_MOTION_2D`
   (combine the two later). `smoothEligible()` must count it.
2. **10-bit slots first** (shared with track A, see below).
3. **Draw.** In the renderer, per shown frame, `stream.depth(mediaSeconds)` → `DepthWarpPass.setDepth` →
   `drawEye` twice into a side-by-side target with a depth attachment. The track's depth is already anchored per
   shot, so nothing is normalised on the headset.
4. **Missing depth.** Reuse the previous map for at most one frame and never across a cut, otherwise draw flat and
   ramp the strength back over 150 ms. Reset on seek and flush.
5. **Presentation.** Add a "presented layout" apart from the source's `packing()`: side by side while AI 3D is on
   (Spatial panel `StereoMode.LeftRight`; Home `WindowStereo.apply(view, 1)`, else Spatial). Full side by side needs
   a double-width surface; start with that and check the Spatial panel honours it.
6. **Demand and lifecycle.** `noteDemand` for the depth stream from `frameArrived`; close it with the session.
7. **State.** `Preparing(AnalysisComputer)` until the first chunk, then `Ready`; `NoAnalysisComputer`,
   `ConvertedStream` or `Failed` otherwise.
8. **Captions** stay at the window plane (convergence 1.0 puts nothing in front of it); check on the headset.
9. **Tests.** JVM tests for the hold and ramp rules; end to end with `scripts/dev-jellyfin.sh` and the Mac worker;
   then a headset run.

### M3: better photo depth (small)

**Built; comparing depth quality on real photos on the headset is what is left.**

Pick the input by the picture's shape (518×294 wide, 686×518, 518×686 tall) with a letterbox instead of today's
stretch to 686×518. No new download: each size is built from the same weights.

### M4: on-device video spike (medium, after M2)

The benchmark answered the latency question below: 50 ms of lead is not enough at 392×224, about 100 ms is.
The design worth testing: 392×224 depth on **every other frame**, the next frame reusing it (within the one-frame
rule), plus an own map at each cut (48×48 luma check, as on Apple). That needs 12 maps/s at 24 fps and 15 at
30 fps, about half of what was measured. The open question is latency: Media3 hands frames to the renderer up to
50 ms early and inference took 34–42 ms. Spike:

1. Log the real lead of each frame at the renderer.
2. If it is too short, try releasing frames earlier (a `MediaCodecVideoRenderer` release-control override).
3. Downscale the frame on the GPU and read it back with a pixel buffer object; measure that cost (the probe's
   numbers include the model's tensor copies but not this).
4. Normalise with `VergenceCore`'s depth maths (`DepthAnchor`, `DepthRefinement`, `DepthCutMatcher`; it already
   compiles for Android) through a binary C entry point in the Swift core. Do not rewrite it in Kotlin.
5. Run the video criteria. 60 fps titles stay on the analysis computer.

## Shared with track A: decide once

- **10-bit HDR.** `SmoothMotionRenderer` copies decoder frames into `RGBA8` slots, which would throw away HDR
  under AI 3D. HDR titles need 10-bit or half-float slots and a BT.2020 PQ 10-bit window (the AI HDR path has
  the window), and the colour metadata must survive. Not yet verified on the headset: whether
  `samplerExternalOES` keeps 10 bits, or `GL_EXT_YUV_target` is needed. Until this is done, AI 3D is off for HDR
  titles rather than silently 8-bit. On-device depth would read a tone-mapped SDR downscale.
- **One thermal budget.** Object audio and depth are tested together: track A's object-audio spike should use
  this probe's inference loop (`Bench.sustain`) as its GPU load instead of a synthetic one, and M2 and M4 are
  measured with object audio playing. Neither has been tested yet.

## File ownership

| Files | Owner |
|---|---|
| `Quest/depth/**` (new), `PhotoDepth.kt`, `StereoPhoto.kt`, `DepthWarpPass.kt`, `assets/smooth-motion/depth_warp.*`, a new `AiThreeDPass.kt` / `AiThreeDController.kt`, depth parts of `AnalysisCoordinator.kt`, `scripts/quest-depth-probe/**` | AI 3D |
| `SmoothMotionRenderer.kt`: decoder → texture path, formats, colour | track A; AI 3D adds one draw call into its pass |
| `PlaybackSession.java`, `data/Playback.kt` | data layer / playback; AI 3D changes only `requestAnalysis`, `applyVideoSurface` and `AI3DState` |
| `SpatialPlayerActivity.kt`, `PlayerPanels.kt`, `ui/**`, `Ai3dUi` | UI; needs the presented-layout stereo mode and the source label |
| `app/build.gradle` (`implementation project(':depth')`), `settings.gradle`, `build.gradle` (library plugin) | landed with M1 |

## The probe

```bash
scripts/quest-depth-probe/run.sh                  # about 25 minutes: model build, NPU access, GPU and CPU timings, sustained load
scripts/quest-depth-probe/run.sh --quick          # about 2 minutes
scripts/quest-depth-probe/run.sh --convert-only   # about 1 minute: build the models on the headset and self-test them
scripts/quest-depth-probe/run.sh --serial SERIAL  # choose a headset (Quest 2, 3S)
```

It installs only `com.illixion.convolution.quest.depthprobe`, changes no settings and removes itself. It refuses to
run without a Quest and skips emulators. The first run builds the models and references with `convert/make.sh`
(needs `uv` and a JDK 21, about 200 MB of downloads), checking the exports and the on-device conversion against
PyTorch on the Mac. Everything generated,
including results, is under the ignored `build/quest-ai3d/`. Keep the headset worn: results record whether it was
awake.

The video chain benchmark works the same way (package `…quest.ai3dbench`, results under the ignored
`build/quest-ai3d-bench/`):

```bash
scripts/quest-ai3d-bench/run.sh --quick                 # about 5 minutes: 1080p, 24 and 60 fps
scripts/quest-ai3d-bench/run.sh                         # about 90 minutes: every configuration, then three sustained runs
scripts/quest-ai3d-bench/run.sh --serial SERIAL         # a Quest 2 or 3S, unchanged; needed with two Quests connected
scripts/quest-ai3d-bench/run.sh --phases sustain --sustain 1080p:30:2:392x224:30
```

It needs a Mac with ffmpeg, uv and the Android SDK; the first run makes its clips (~350 MB) and exports the
models. A Quest 2 needs developer mode and USB debugging. Leave the headset plugged in; it refuses to start while
another app is in the foreground (`--force` overrides).

## Still to measure

- Quest 2 and 3S: everything (the probe covers the model build and self-test, `quest-ai3d-bench` the video chain).
- The weights download from the headset itself (M1).
- Quest 3: 30 minutes unplugged; in the real player (Media3, the Spatial SDK compositor and object audio); 10-bit
  sampling of decoder surfaces; side-by-side presentation in both players; GPU memory; the cause of the slow spells;
  a zero-copy path from the frame texture to the model.
- Depth quality at 392×224 on real films, by eye.
