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
