# Automatic subtitle sync from speech activity (investigation, 2026-12-18)

**Question:** can the AI Captions machinery sync a downloaded SubDL subtitle with no user input, fast enough to do it automatically?

**Answer: yes for a constant offset, and worth building. Prototype only so far, not run on real footage.**

## Approach (ffsubsync / alass style, no transcription)

1. The caption audio readers (`MatroskaCaptionAudio`, `HLSCaptionAudio`, the file reader) already decode the audio
   from the playhead on and feed `VoiceActivity` (`DialogueAudio.swift`, 20 ms frames, adaptive noise floor), which
   knows where speech is. No speech model needs to run.
2. Turn speech spans and the SRT's cue spans into 0/1 signals on a 0.1 s grid and find the shift that
   maximises their (mean-removed) overlap, searched over ±120 s.
3. Apply it as `SubtitleController.delay` when confident; the existing store (`SubtitleStore`) then keeps it for
   every device, so the work is done once per title.

## Measurement (`subtitle-auto-sync-prototype.py`, synthetic)

Cues of 1–4.5 s every 1–9 s, speech = the cues shifted by a true offset in ±60 s with 0.15–0.2 s edge jitter, plus
unrelated speech/VAD false positives, 60 trials each:

| subtitle lines with no speech match | audio window | correct (±0.4 s) | search cost (Python bitsets) |
|---|---|---|---|
| 10% | 20 s | 70% | 3 ms |
| 10% | 45 s | 100% | 11 ms |
| 10% | 90 s | 100% | 20 ms |
| 40% | 45 s | 72% | 12 ms |
| 40% | 90 s | 98% | 19 ms |
| 40% | 180 s | 100% | 34 ms |

The correlation itself is negligible (tens of ms; Swift/Accelerate is faster). **The cost is getting the audio:**
decoding 90 s of audio is a fraction of a second for a file, but a stream (HLS remux, YouTube) only has audio as
fast as it downloads, so a 90 s window needs ~90 s of segments fetched (the caption reader already fetches ahead
of the playhead at faster than real time for local and LAN sources). Realistic result: **a title that starts
playing is synced about 20–40 s in (needs ≥45 s of speech)**, and never again after that because the offset is stored.

## Confidence

A wrong peak is possible on short windows. Score the best shift as (peak − mean)/σ of all shifts; in the prototype
correct answers sat at ≥2.3 and wrong ones went up to 3.5 on 20 s windows, but at ≥90 s windows the gap opens
(correct ≥2.9–4.9, wrong ≤2.9, usually ~0). So: only apply automatically when the window is ≥90 s of speech **and**
the peak is ≥4 σ and clearly above the second-best non-adjacent peak; otherwise do nothing and leave the manual
Timing control. Always allow Undo ("Reset Timing" already exists), and never overwrite a delay the viewer set.

## What it does not cover (the real risks)

- **Frame-rate drift** (25 vs 23.976 fps subtitle timing): a linear drift, not an offset. Fix by correlating two
  windows (start and ~20 min in) and fitting offset and rate; not prototyped.
- **A different cut** (director's cut, ads removed, split parts): piecewise offsets, needs windows across the film.
- **Music, singing, effects** counted as speech by the energy VAD (the prototype adds false positives, but real
  film audio is worse). The caption path's `DialogueMixer` (centre channel) helps; ML VAD would help more.
- **Foreign-language or SDH subtitles** whose lines don't coincide with speech (SDH sound cues) lower the score.
- Real numbers need real footage: run the correlator against the dev Jellyfin's films with SubDL subtitles shifted by
  known amounts before building the UI.

## Suggested build order

1. `SubtitleSyncEstimator` (pure Swift, tested like `VoiceActivityTests`): spans in, offset + confidence out.
2. Collect speech spans in the caption audio path while any stored/downloaded SubDL track is showing, even with AI
   Captions off (reuses the reader, runs no recognizer).
3. Apply through `SubtitleController.delay` with a "Synced automatically (−2.4 s) · Undo" notice; persisted by the store.
4. Second window for drift; only then consider the alass-style piecewise fit.

## Built (2026-12-18, branch `subtitle-auto-sync`)

Steps 1–3 of the build order; step 4 (drift) is not built.

- **`SubtitleSyncEstimator`** (`Packages/GeneratedCaptions`, Foundation only): cue and speech spans on a 0.1 s
  grid, mean-removed overlap by prefix sums (≈30 ms for ten minutes of audio against a two-hour film, ±120 s).
  Detected speech pauses up to 0.4 s are bridged. Confidence: ≥ 90 s of speech, peak ≥ **5.5 σ** and ≥ **2 σ**
  above the best shift outside the peak (the peak = the stretch above half its height, plus 1 s either side;
  walking down until the score rose again stopped at real audio's first ripple). The prototype's 4 σ was too
  low: speech unrelated to the cues (another episode's subtitle) peaked at up to 4.5 σ in 1,890 synthetic
  trials and passed 4 σ / 1.5 σ six times. Tests: `swift test --filter SubtitleSyncEstimatorTests`.
- **`RAVESpeechActivityReader`**: reads the caption audio sources (remux fragments, HLS segments, the film's
  object-audio scene, or the file through `AVAssetReader`), takes the dialogue channel with `DialogueMixer`,
  and marks speech with **SoundAnalysis's built-in classifier** ("speech" ≥ 0.3 over 0.5 s windows, 50 %
  overlap), not `VoiceActivity`. The energy detector failed on real footage (below). No recognizer runs.
- **`SubtitleAutoSync`** (app): runs while a stored SubDL subtitle shows with no timing set, reads a stream
  60 s ahead of the playhead (about what the player buffers) and a local file as far as it needs, re-estimates
  every 15 s of new speech, gives up after 15 min of audio. A confident result becomes
  `SubtitleController.delay` (persisted by the store), with "Synced automatically (−2.4 s) · Undo" in the
  picture's corner for 10 s and beside the timing control in the Subtitles menu (tvOS: "Undo Automatic Sync"
  in the menu). A subtitle synced, found in step or undone is not tried again (`SubtitleAutoSyncLedger`,
  a JSON file, never the defaults). Settings → Subtitles → Timing switch, on by default.

### Real footage (Tears of Steel, CC-BY, 12 min, the official English SRT)

`SubtitleSyncFootage` in the package's tests (run by hand with `SUBTITLE_SYNC_AUDIO`/`SUBTITLE_SYNC_SRT`),
the SRT shifted by −58.9 … +95 s, the audio read from 0, 60 and 120 s as playback would:

| audio | detector | result |
|---|---|---|
| stereo mix (AIF) | energy (`VoiceActivity`) | right shift ±0.2 s every time, but peak 3.5–4.5 σ, margin < 1 σ: never applied |
| stereo mix (AIF) | classifier | every shift found with **0.0 s error** (against the published SRT's own +0.1 s), 5.7–6.6 σ, margin 3.4–4.0 σ, confident after **325–370 s** of film |
| 5.1 AC-3 (centre channel) | classifier | same: 0.0 s error, confident after 355–390 s |
| stereo mix, 500 random unrelated cue lists | classifier | **0 confident**, highest peak 4.6 σ |

Tears of Steel is sparse in dialogue (136 s of cues in 12 min), so the 90 s speech floor is what sets the time:
a dialogue-heavy title gets there in a few minutes. On a stream that time is film time (60 s lookahead); on a
local file it is the decode (12 min of audio classified in ~10 s in a Debug build on an M-series Mac).

### Not verified

- No device run: the app builds on all four platforms but auto-sync has not been watched happening on a
  Vision Pro, iPhone, Apple TV or Mac, nor through the remux/HLS/film-player sources (only `AVAssetReader` on
  files was exercised by the harness).
- The dev Jellyfin's seed media has no speech, so the server store path (delay saved on the server) is untested.

### Follow-ups

- Frame-rate drift: a second window ~20 min in, fit offset and rate (25 vs 23.976 fps).
- A different cut: piecewise offsets (alass-style) from windows across the film.
- Reading ahead faster on LAN streams than the 60 s lookahead, if the remux can serve audio without the picture.
