# Quest AI 3D plan (photos and video)

Status: 2026-12-22. Measured on a Quest 3 (SXR2230P, build 53145330026600520) and an M2 Max Mac. No Quest 2 or
3S was available. Read with [quest-av-fidelity.md](quest-av-fidelity.md) (track A),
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

The app uses the legacy TFLite 2.16.1 GPU delegate, which rejects the ViT's 3-D tensors
(`CONCATENATION: Expected a 4D tensor … got 1x1x384`; the Qualcomm export: `Unrecognized Write selector`).
LiteRT 2.x's GPU accelerator runs **both unmodified exports correctly** (checked on Metal; the community one also
on Adreno). So photos need a runtime change, not a new model.

Our own `litert-torch` export gives any input size. Three traps, all handled in
`scripts/quest-depth-probe/convert/export.py`:

1. Run-time position-embedding interpolation and the attention mask need `GATHER_ND` and `BROADCAST_TO`, which the
   GPU accelerator does not support. Precompute both.
2. **LayerScale as a separate multiply is computed wrongly on the GPU and returns a garbage depth map with no
   error** (correlation 0.1–0.5; seen with LiteRT 2.3.0 on Metal). Fold it into the preceding linear layer.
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

## Go / no-go criteria

Measured per headset model. A model that has not been measured uses the analysis computer for video, and for
photos tries the GPU and keeps it only if the self-test passes.

**Photos on device:** the GPU self-test passes (correlation ≥ 0.999 with the stored expected map), a photo takes
≤ 1 s after load, and load takes ≤ 5 s. **Quest 3: go.** Quest 2: run the probe. Qualcomm quotes up to 2.5× the
GPU performance for XR2 Gen 2 over Gen 1 ([platform page](https://www.qualcomm.com/xr-vr-ar/products/vr-mr-series/snapdragon-xr2-gen-2-platform)),
so about 0.45 s at 686×518 is the expectation, not a measurement.

**Video on device**, all of these in the real player (decode, compositor, UI, object audio if the title has it),
unplugged, for 30 minutes:

1. Every shown frame's depth is at most one source frame old, and the first frame of a shot has its own map.
2. No late warp frames and no dropped video frames.
3. Thermal status ≤ light, headroom < 0.9, no audio underruns.
4. Battery below 45 °C, drain ≤ 30 % an hour (proposed; the user's call).

**Quest 3 today: no-go.** Every-frame depth at 24 fps leaves no margin, 30 and 60 fps are out of reach, and the
30-minute conditions are untested with the temperature already at 48 °C after probing on mains power.
**Quest 2: no-go expected** (32 ms becomes about 80 ms), to be confirmed.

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

## Milestones

### M1: photos on the GPU (small)

- New module `Quest/depth`, an Android library in **Java only**, with `implementation`
  `com.google.ai.edge.litert:litert:2.5.0` and `litert-gpu:2.5.0`. LiteRT 2.5.0 carries Kotlin 2.4 metadata and
  the app's Kotlin 2.1.0 refuses it even when no Kotlin file names a LiteRT class; a Java module behind
  `implementation` builds with 2.1.0 (checked). Upgrading Kotlin and the Compose plugin to 2.3+ is the other way.
  The three native libraries add about 10.6 MB uncompressed, and replace TFLite 2.16.1.
- `PhotoDepth` uses it with the **same model file it downloads today** (same revision and SHA-256).
- Self-test on first use per app version and OS build: run one bundled input and compare with a small stored
  expected map (64×48 is enough). Fail → CPU, and log it.
- Keep **one** compiled model for as long as a viewer or slideshow is open, and keep the GPU program cache
  (`serializationDir`, `modelCacheKey` = model name, `serializeProgramCache`). Give the CPU fallback four threads;
  LiteRT's defaults took 6.7 s.
- Done when: unit test for the self-test maths, debug build, and a headset run showing GPU and about 0.2 s.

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

Our multi-size export: landscape and portrait inputs with a letterbox instead of today's stretch to 686×518.
Needs a place to host the two files (**user's decision**: Hugging Face repository or GitHub release).

### M4: on-device video spike (medium, after M2)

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
| `app/build.gradle` (`implementation project(':depth')`), `settings.gradle` | whoever lands M1, announced |

## The probe

```bash
scripts/quest-depth-probe/run.sh                  # about 25 minutes: NPU access, GPU and CPU timings, sustained load
scripts/quest-depth-probe/run.sh --quick          # about 1 minute
scripts/quest-depth-probe/run.sh --serial SERIAL  # choose a headset (Quest 2, 3S)
```

It installs only `com.illixion.convolution.quest.depthprobe`, changes no settings and removes itself. It refuses to
run without a Quest and skips emulators. The first run builds the models and references with `convert/make.sh`
(needs `uv`, about 200 MB of downloads), checking the exports against PyTorch on the Mac. Everything generated,
including results, is under the ignored `build/quest-ai3d/`. Keep the headset worn: results record whether it was
awake.

## Still to measure

- Quest 2 and 3S: everything.
- Quest 3: 30 minutes unplugged; with video decode, the Spatial SDK compositor and object audio; 10-bit sampling
  of decoder surfaces; the frame lead for M4; side-by-side presentation in both players; GPU memory.
- Depth quality at 392×224 on real films, by eye.
