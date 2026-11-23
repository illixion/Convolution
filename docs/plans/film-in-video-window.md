# One player: object-audio films in the video window

Status (2026-11-23): phase 1 done; phases 2-3 next; object films stay in the film player until then.
- **Phase 1 result** (owner, headset): Baby Driver opened in the video window plays without judder, with Smooth
  Motion on and off, and the controls are flush. So the judder and the floating controls belong to the film
  player's picture path. The Smooth Motion hypothesis below was wrong as stated: the video window doesn't
  interpolate a 4K 24 fps picture in 2D either (VideoToolbox's interpolator stops at 1080p), and it is smooth.
- **Route switched, then switched back the same day.** The owner first asked to drop the film player
  ("delete the other player so this doesn't occur accidentally"), and object-audio files went to the video
  window. Then came the rule that outranks it: "full support across all object audio codecs WITH full object
  audio, never stepping down to 5.1/7.1". The window plays only Jellyfin's remux with the file's own sound (no
  objects; a DTS:X 7.1 file got its stereo AC-3). So `objectFilmsInVideoWindow` defaults to false again
  (debug `filmRoute player=videoWindow` for one run), and **phases 2-3 are what lets films leave the film
  player**: the window has to play the objects before it gets the films.
- **Object audio, codec by codec (2026-11-23).** Through the plugin: TrueHD Atmos (truehdd), DTS:X (harletty,
  sideload builds list `dtsx`), E-AC-3 JOC. A disc's own sound on the device: DTS-HD MA lossless in its own
  layout (sideload), TrueHD only as its AC-3 core (5.1; the open gap), AC-3/E-AC-3 through AudioToolbox. Plain
  DTS-HD MA (not DTS:X) is not served by the plugin, so an App Store build plays such a disc silent.

Original plan text follows. Decided with the owner on 2026-11-05 ("replace the film
player with the video window"), asked for again 2026-11-23 after Baby Driver (4K HDR10, Atmos) judders and its
controls float in front of the picture, while every ordinary video in the same app plays well.

## What is wrong with the film player today

Everything below was observed on the headset on 2026-11-23 (build `dcc6d1a4`, Baby Driver, plugin picture tier
"original", server healthy):

- **Judder.** The app is not the bottleneck: main thread 7% busy, every other thread under 3%, picture buffered
  1.6 s ahead and steady, audio 0 underruns, servo serving segments at ~3x realtime. The film's flat picture is
  never interpolated (`smoothMotion` is offered only while the stereo engine runs, FilmPlayerView
  `smoothMotion: stereoSource != nil && ...`), so a 23.976 fps film plays at 24 fps on its own plane. The video
  window turns Smooth Motion on for 24-30 fps pictures (Smart Activation's suggested rule) and shows 48 Hz.
  This is the leading hypothesis, **not yet proven**; the 2026-11-05 session saw the same lag on this file at
  4K and at 1080p, with an idle CPU, and never diagnosed it.
- **Controls in front of the picture.** The film's picture is a RealityKit plane (`RAVEVideoPlaneView`, a
  `VideoPlayerComponent`) in a window; the video window's 2D picture is a layer. A RealityKit plane is placed
  behind the glass by a measured constant (`planeDepthTrim`), the chrome is not, so they differ in depth
  (`visionos-video-players.md`). The notes record no verified recipe for a flush RealityKit picture.
- **Fewer features.** No AI 3D (Real-Time / Pre-Processed) choice, no depth-model picker (added 2026-11-23),
  no AI Upscaling, no A-B loop, no previous/next, no episode carry-over, no playback-info route reasons for
  the plain picture, a separate Adjustments window.
- Two codepaths to keep in step: `FilmPlayerView` (1.5k lines) and `VideoWindowView` + `VideoWindowModel` (4k).

## Goal

A Library film with object audio opens in `VideoWindowView`: the usual picture (native Metal player, same HDR
and Dolby Vision handling, Smooth Motion, AI 3D, AI Upscaling), the usual chrome, flush; the object audio plays
beside it through the film engine. The film player stays only where its own decoder is the point: Blu-ray
discs, MVC 3D remuxes (`FilmDecodedPicture`), and offline `FilmPackage` downloads until those have a route.

## Design

**The audio engine leads, as it does now.** RAVEFilm's clock is the audio render position (`FilmPlayer`
re-anchors on play, seek, speed; skew is measured). Making the window's `AVPlayer` the master would mean
re-anchoring a 12-element scene engine to a clock that jumps on HLS stalls and quality switches. Instead the
video window follows:

1. `FilmPlayer.load(picture:audio:)` already takes a picture source and an audio source for discs. Add a
   `NullFilmPicture` (duration, no frames; the timebase still runs) and a `FilmAudioSource` over
   `FilmStreamingAudioSource` so the plugin's scene plays without the plugin's picture segments. No picture
   fetch, no second decode.
2. A `FilmClockFollower` (app side, one small type) owns the window's `AVPlayer` start: `setRate(1, time:,
   atHostTime:)` at the host time the audio starts (`FilmPlayer`'s `startLead` already exists for this), and a
   drift controller that nudges `rate` within ±1.5% when the picture is more than 40 ms off the film clock,
   and re-seeks past 250 ms. Seeks, pauses, speed and mute go film-first, then the follower.
3. The window's own commands (`playCommand`, `seekCommand`, `setSpeedCommand`, volume, mute) route through one
   `PlaybackAuthority` seam on `VideoWindowModel`: the AVPlayer for a plain video, the film clock when a
   `FilmCompanion` is attached. That seam is the only change to the 2.8k-line model's hot paths.
4. Native audio is silenced (the AVPlayer item's audio selection off or volume 0) while the companion plays.
5. Everything the film player owned that is not picture moves with the companion: Sound and Picture window,
   room and reverb, audio quality governor, Cinema Room Sound / head-locked, object map, forearm remux. These
   are driven by `FilmSession` already, not by `FilmPlayerView`, so they attach to the window unchanged.

**Picture** comes from Jellyfin's own HLS remux of the file (`streamPlan`, HDR range types kept), the route every
ordinary Library video takes. Picture tiers (1440p/1080p from the plugin) stop being needed for 2D; 3D keeps
using the window's AI 3D path, which already steps down by itself.

## Phases (each ends on a build of all four platforms and a headset check; each is shippable alone)

1. **Prove the hypothesis (small).** Same film, window path: play Baby Driver in the video window with Smooth
   Motion on and off (a debug route override, not shipped). Confirm the judder is the missing interpolation and
   the controls are flush. If Smooth Motion is not the cause, the plan changes before anything is built.
2. **Engine without a picture.** `NullFilmPicture`, the streaming audio source, `FilmPlayer` audio-only mode.
   Check on the headset with `film`: clock, skew, segments, 0 underruns, same as today.
3. **The follower.** `FilmClockFollower` and `PlaybackAuthority`, behind a developer setting. Check: start, 10
   seeks, pause/resume, 0.5x/2x, a 30-minute run, drift readout < 40 ms (`film` + `videoAudio`).
4. **Route.** `playbackRoute` returns the video window for object-audio films; the film player keeps discs and
   MVC. Resume, episode carry-over, subtitles, skip segments, progress reporting come from the window.
5. **Remove** what the window now covers from `FilmPlayerView` (chrome, menus, stereo plumbing), keeping the
   decoded-picture path. Update `hypnos-film-player.md`, `hypnos-video-window.md`, CLAUDE.md.

## Risks and open questions

- **A/V sync cannot be judged from here**: the debug numbers say the clocks agree, an ear says whether it is
  right. Phase 3 needs the owner's check on real dialogue.
- HLS startup on the AVPlayer is not instant; `atHostTime` needs the item ready first, so play waits for
  `readyToPlay` and re-anchors the audio, not the other way round.
- Stream quality switches and the remux renewal (`renewJellyfinStreamAfterBackground`) rebuild the item; the
  follower must re-lock after each.
- Cinema's Big Screen / HUD lend the window's `AVPlayer` already; the film's Room Sound uses the film stage.
  Both must keep working together (they do not today: Room Sound is film-only).
- Dolby Vision profile 5 is shown by the system layer only; the window already handles it.
- Offline `FilmPackage` downloads and Blu-ray ISOs have no HLS route; they stay on the film player.

## Not in this plan

- Replacing the film engine, or changing the plugin.
- Removing the RealityKit plane: Cinema modes and AI 3D still use it.
