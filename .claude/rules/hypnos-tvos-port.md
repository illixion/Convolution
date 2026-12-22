---
paths:
  - "**/Views/TV/**"
  - "**/TVTab.swift"
  - "**/TVLab/**"
  - "**/JellyfinPlugin/**"
  - "**/scripts/dev-jellyfin.sh"
---

# Hypnos: tvOS port

The same target builds for tvOS 26.2+ (`SUPPORTED_PLATFORMS` adds appletvos,
appletvsimulator; device family adds `3`, alongside iOS/iPadOS's `1,2,7`).
Compile check:

```bash
xcodebuild -project Hypnos/Hypnos.xcodeproj -target Hypnos -sdk appletvos \
  SDKROOT=appletvos SUPPORTED_PLATFORMS='appletvos appletvsimulator' \
  TARGETED_DEVICE_FAMILY=3 TVOS_DEPLOYMENT_TARGET=26.2 CODE_SIGNING_ALLOWED=NO \
  SYMROOT=<scratch dir> build
```

**Always compile all three platforms before committing.** tvOS is the
strictest of the three SDKs here — several APIs the iOS build happily links
(`Slider`, `DatePicker`, `DisclosureGroup`, `popover`, `.textFieldStyle(.roundedBorder)`,
`UIPasteboard`, `Gauge`, `navigationBarTitleDisplayMode`, `DragGesture`,
`UIActivityViewController`, `FileDocument`/`fileExporter`/`fileImporter`,
`WebKit` at all) are unavailable on tvOS, and the whole shared module
(views the tvOS UI never presents included) has to compile as one target.

## Root UI: a real Apple TV app, not a squeezed iPad UI

`Views/TV/` is a from-scratch root, selected in `HypnosApp` for `os(tvOS)`
(`TVRootView`, a `WindowGroup` alongside iOS's), built for a Siri Remote and
the focus engine — it shares data (`AppModel.galleryImages`/`galleryVideos`,
`MediaContainer`, `FilmSession`) with the visionOS/iOS screens but reuses
almost none of their views, whose gestures and chrome are touch/gaze-shaped:

- **`TVRootView`** — a plain `TabView`, which tvOS renders as the platform's
  own top tab bar with no ornament or custom chrome needed. Tabs: Pictures,
  Videos, Albums, Filters (only for Stash and Photos,
  `LibrarySource.offersFilters`), Library (once Jellyfin is set up), Settings
  (`TVTab.swift`, a small tvOS-only enum — not an extra case on the shared
  `Tab`, which is keyed to `RAVEA11y`/`RAVETabItem` and the visionOS/iOS
  developer-tab rules). No Windows tab (one scene, nothing to summon).
  Now Playing (`NowPlayingHubView`: this Apple TV's players and music, and each paired
  device's, with their controls). The Console (RAVEConsole's live log) is a page under
  Settings → Developer, not a tab (2026-12-15).
- **`TVFiltersTabView`** — what `FiltersTabView` offers for the library in
  force, laid out like the Settings tab: a page of rows showing their value
  (Saved Views, Search, Sort, then Galleries or Groups, Tags, Studios,
  Performers, Rating, Activity for Stash; Sort, Albums, People, Kind,
  Favorites Only, Date for Photos), each opening a page of checkmarked rows.
  It edits `AppModel.currentFilter` / `currentVideoFilter` and the saved
  views directly (a Pictures/Videos switch picks which, starting on the grid
  browsed last); one generic editor serves both criteria types through
  `TVFilterCriteria`, a protocol the two conform to in that file. No
  `Picker` pages (see the Settings rule below), and the controls tvOS lacks
  become rows: a rating is a row per star count, the Photos date range a row
  per span ending today ("Last 30 Days"; a range set on another device shows
  as its dates), activity counts a number field. A multi-select page lists
  the chosen values first, then the rest (Stash searches the server as you
  type). Saved views apply on Select; holding Select offers Update, Set as
  Default and Delete. As elsewhere, changes apply when the tab is left:
  `TVRootView` compares both filters with how they were when Filters opened
  and reloads the grid whose filter changed.
- **`TVPicturesTabView` / `TVVideosTabView`** — `LazyVGrid` over the same
  source/filter/pagination the visionOS/iOS grids use
  (`loadInitialGallery`/`loadNextPage`/`hasMorePages`, and the `Videos`
  equivalents). Cells are plain `Button`s styled `.buttonStyle(.card)` for
  the standard tvOS focus lift — no custom hover/press gesture code. Holding
  Select opens the same `.contextMenu` quick actions as the other platforms
  (`MediaQuickActions`; Library lockups use `LibraryItemContextMenu`).
  Thumbnails load through the existing `MediaThumbnail` view
  (`Views/MediaThumbnail.swift`), already gesture-free and cross-platform.
- **`TVPhotoViewerView`** — fullscreen image. Siri Remote left/right
  (`.onMoveCommand`) move prev/next, Play/Pause (`.onPlayPauseCommand`) starts
  the app's slideshow (below) over what the viewer was opened from, Select
  shows the picture's info and rating (`TVMediaInfoPanel`: the read-only
  half of `MediaDetailSheet` — title, date, picture, format, size, studio,
  performers, tags, galleries — for a Stash picture, and a row of five star
  buttons that rate it through `AppModel.updateImageRating`, as the grid's
  quick actions do), Menu (`.onExitCommand`) closes that, then dismisses.
  **A step slides at once** (2026-12-15): the swipe used to wait for the next
  picture's download and decode before animating, seconds on the Apple TV.
  Now the slide starts on the move command with the read-ahead decode
  (`TVDecodedPhotos`: the pictures either side, decoded and
  `preparingForDisplay()`d, ~33 MB each at 4K) or the grid's cached thumbnail,
  and the full picture sharpens in place when it lands. **Zoom**: Up (a press
  or a swipe) zooms 2× then 4×, centred; while zoomed a swipe on the touch
  surface pans (`TVTouchPan`, a `UIPanGestureRecognizer` for indirect touches,
  enabled only while zoomed, so an unzoomed swipe is still a step), clickpad
  presses pan a quarter screen or zoom (up/down), and Menu returns to fit
  before it closes the viewer. A hint capsule says how for 2.5 s after each
  change. Checked in the simulator with remote presses (step, zoom, pan,
  Menu, rapid steps); touch-surface panning needs the real remote.
  None of
  `PhotoDisplayView`'s rendering tiers, adjustments or 3D modes are reused.
  An animated GIF, APNG, WebP or HEIF sequence plays through ImageIO
  (`TVAnimatedImageView`: `CGAnimateImageDataWithBlock` hands one decoded
  frame at a time to a `UIImageView`, with the file's own timing), its first
  frame decoded like any picture meanwhile. Memory is the encoded file plus
  the frame on screen: a 72 MB 4K GIF held the simulator app at ~160 MB while
  playing, back to ~60 MB once closed. **Animated JPEG XL stays still**:
  ImageIO decodes only its first frame (`CGImageSourceGetCount` is 1 for an
  animated `.jxl`, on macOS too), and the WebKit/WASM decoder the other
  platforms use doesn't exist here.
- **`TVVideoPlayerView`** — `AVPlayerViewController` via
  `UIViewControllerRepresentable`. Its Info panel (a swipe down while it
  plays) shows the title's details through `AVPlayerItem.externalMetadata`
  (`PlayerDetails.externalMetadata`: title, subtitle, overview with the
  details' rows, genre, year, art), set on the template item and a looper's
  copies when the details arrive. **There is no WebKit fallback on tvOS** —
  WebKit doesn't exist there at all — but it still follows the same two
  moves every other AVFoundation path in the app makes before opening a URL:
  a `photos-asset:///` identity resolves through `PhotosAssetStore` first;
  every other source runs through `NativeVideoDecodeProbe.canPlayNatively`
  (which is what the VP9 supplemental decoder below actually unlocks — VP9
  *inside an MP4* can decode, but AVFoundation can't open the WebM or MKV
  *container*). An original it refuses is next offered to the on-device
  Matroska remux (`MatroskaRemuxService`: MKV/WebM to fMP4 HLS on loopback,
  lossless; see "Matroska remux" in `hypnos-video-window.md`), so a WebM or
  MKV plays natively with no server involved; a Library title only when it
  plays the file itself (Settings → Jellyfin → Play MKV Files on This
  Device), not a stream Jellyfin made. Only then does it fall back to Stash's HLS
  transcode (`GalleryVideo.transcodeStreamURL`), the last tier here (no
  WebKit); a source with none of these reports it can't play rather than
  showing a stuck black screen. On an SDR TV an HDR remux is served as one
  muxed media playlist, since AVPlayer refuses an HDR master on a display
  that can't show HDR. Every URL goes
  through `MediaAuthorization.shared.asset(for:)`/`authorizedURL(_:)` so a
  Stash server behind a login authenticates like everywhere else in the app
  (see "Auth" below). DEBUG-only `tvAutoOpenPictureIndex=N` /
  `tvAutoPlayVideoIndex=N` launch args (mirroring `tvInitialTab`) open a
  specific gallery item's viewer/player immediately, since there is no other
  way to drive a tap into either view for testing this path. Subtitles are the
  app's own `SubtitleController` (`SubtitleSource.forVideo`: Jellyfin,
  Stash captions, local sidecars), drawn in `contentOverlayView` and chosen
  from a Subtitles transport-bar menu; see `hypnos-library-jellyfin.md` →
  Subtitles. Verified in the simulator on the dev seed's `Subtitle Window`
  (streamed embedded SRT over an HLS remux) and `Twin Horizon` (direct-play
  MP4).
  **Now Playing and remote control (2026-12-15).** The equalizer's stream path mutes the AVPlayer, and
  MediaRemote never makes a muted player the Now Playing app, so nothing showed in Control Center or the
  iPhone's Apple TV remote. `TVPlayerNowPlaying` publishes title, series, artwork and timeline to the app's
  default center itself and routes play, pause, ±10 s and scrubbing to the player (`updatesNowPlayingInfoCenter`
  doesn't exist on tvOS; its artwork closure must be nonisolated or MediaPlayer's queue traps on it). The player
  feeds `LocalPlaybackRegistry`, so a paired phone can control it (`PeerRequest.video`), and Send to Device moves
  the title (pause, send at the paused playhead, close here). **The transport bar is set only when its menus
  change** (`refreshTransportBar`'s signature): it used to be reassigned for every observed change, AI captions'
  status and the speaker download percentage included. Status text is refreshed at most every 15 s. There is no
  Zoom menu on purpose (one was added and removed 2026-12-15 at the user's request).
  **The pause at 60 s (found 2026-12-15, not an app bug).** On an Apple TV whose sound goes to AirPlay
  speakers (HomePods) and which also takes the TV's own sound over eARC, every title paused ~0.7 s about
  60 s in. The sysdiagnose shows the chain: the display mode switch at the start of playback (Match Frame
  Rate; the app's `stateDisplayCriteriaFirst` or AVKit's own, either one) resets the HDMI link, the TV
  restarts its eARC stream, and tvOS's `earcplayerd` plays it (silence) to the speakers; after 61 s of
  silence it moves to `Measurement` mode, which rebuilds the shared AirPlay output device (`AggDev` n → n+1,
  both BufferedAudio hoses torn down), every app gets
  `AVAudioSessionRouteChangeReasonRouteConfigurationChange`, and AVPlayer stops its timebase until the new
  route is primed, then resumes ~0.1 s back. Every eARC restart in the archive is followed 61 s later by
  that switch. A simulator has no HDMI, eARC or AirPlay route, so it never shows it:
  `scripts/tv-playback-hitch-harness.py` (DTS 5.1 MKV through the FFmpeg remux, plain / Stable Audio / ML /
  EQ, with and without Cues) plays past 80 s with no stall in all of them.
  A Stash scene also gets a **Rating** menu in the transport bar
  (`TVSceneRating`: No Rating or one to five stars, saved like the quick
  actions' rating); its details are already in the Info panel.
  **Speed** is AVKit's own transport-bar menu (`speeds`), given the other
  players' choices (`PlaybackSpeed.choices`, 0.5-2×). It sets the player's
  `defaultRate`, which every `play()` starts at, so a loop, a looper's next
  copy and a swapped-in stream (YouTube surround, a quality change) keep the
  speed; the coordinator re-applies it before each of those anyway. The
  Library carries it to the next episode (`LibraryPlayback.speed`, reset by a
  new Play). **A swap holds the playhead** (`pendingSwap`) until the seek
  into the new item has landed: progress reports and subtitles read
  `playhead(of:)` meanwhile, because the new item starts at zero and a zero
  sent to Jellyfin is a reset of the viewer's place. Verified in the
  simulator: 2× measured off the dev Stash clip's burned-in timecode, before
  and after a loop.
  **Quality** (`TVPlayerQuality`, a transport-bar menu with a `sparkles.tv`
  icon, since AVKit's speed menu beside it is already a gauge): for a Library
  title the video window's levels and rules (`LibraryStreamQuality.offered`
  for the title's own video bitrate, the saved preference, Auto's
  step-down; a **Sound** menu beside it offers the Sound format, see the
  Library rules: an object-audio title takes a new choice of objects from the
  next Play), and for a YouTube video (sideload builds) Auto plus the
  renditions its master offers, a chosen one playing a loopback copy of the
  master holding only it, as in the video window (surround is spliced into
  the master first, and a size's HDR copy the player refuses drops to SDR).
  A pick swaps the stream at the playhead; Jellyfin's `streamPlan` renews the
  item's play session and ends the old transcode, and progress keeps going
  to the same item. A pick that lands on a file the player can't open (a
  WebM, or an MKV played on the device) is remuxed on the device first, as
  the first open does, and only then takes the plan's reserve transcode. Auto watches AVPlayer itself: `timeControlStatus`
  waiting for data feeds `StreamStallMonitor`, a time jump or a resume from
  pause restarts its grace, and no frame (`isReadyForDisplay`) within
  `startupTimeout` steps down; the notice shows over the picture. Verified
  against the dev Jellyfin: the menu, switching to 480p and back at the
  playhead (also at 0.5×), the stored resume point after quitting mid-way
  (15 s, not 0), and the startup step-down by pausing the server's container
  as the player opened the stream. Not seen: a mid-play rebuffer stepping
  down (the local server never stalls once playing), and YouTube at all.
- **A remuxed HDR film on Apple TV: master refused, muxed plays, the TV is told the format** (2026-11-29, Spectre
  4K DV 8.1 with 7.1 DTS-HD, LG C1). The remux's HLS master is refused by the player (`AVFoundationErrorDomain
  -11868`, underlying CoreMedia `-17223`) even with the Apple TV's Match Content on, which the open-time probe cannot
  see (it trusts `isPlayable` for HLS). `playbackFailed` then retries once with the session's **muxed playlist**
  (`MatroskaRemuxService.playlistURL(form: .muxed)`). A media playlist carries no VIDEO-RANGE or CODECS, so AVKit
  left the TV in 60 Hz SDR and tone-mapped; `MatroskaRemuxService.displayCriteria(for:)` builds `AVDisplayCriteria`
  from the video's own sample entry (hvcC, dvvC, colour boxes) and the frame rate, and the player stating it
  (`RAVEDisplayCriteriaStatement`, in the coordinator) switches the TV to 24 Hz Dolby Vision. The log line says
  whether Match Content is on. Why the master itself is refused is not known.
- **Verifying it is real Dolby Vision, not a declaration** (2026-11-29). The TV's readout (`videooutput/getStatus`
  `hdrType: DolbyVision`, RGB FULL) only says what the Apple TV declared, and it declared DV even with every RPU
  removed. The control is the debug tunable `remux.dropDolbyVisionRPUs` (`_tune`, off by default): the remux leaves
  every RPU out of a profile 8 picture and keeps dvvC and the criteria. Same film, same moment: with RPUs the TV
  shows the picture (mean luma 38), without them it shows black (mean luma 1.8) while still reporting DolbyVision, so
  the picture is made from the stream's RPUs. Also check the bytes: init segment's DOVI configuration record
  (profile 8, level 6, rpu 1, compat 1), an RPU in every frame (ffprobe side data), and RPUs byte-identical to the
  MKV's (NAL type 62 hashes). Opening a session with the tunable changed reopens it at once.
- **Leaving the original for a server transcode is offered, not done** (2026-11-29). When the original (direct play or
  the remux) doesn't start in 12 s or keeps stalling, `TVPlayerQuality.transcodeOffer` puts a "Play Server-Converted
  Version" contextual action beside Skip Intro (the original keeps loading behind it); steps among transcodes stay
  automatic. A stream the server converts, or an original that is itself a transcode, gets
  `StreamStallMonitor.transcodeStartupTimeout` (90 s): a 4K HDR tone-map in software took ~75 s to its first segment on
  the Mac mini, and 12 s steps stacked a new encoder each time (servo's load reached 100). **The offer button has not
  been seen on a device** (the remux started playing before it was needed). The Apple TV debug token is refused after a
  `build-and-sign --run` install until the app is quit and reopened by hand.
- **`TVSlideshowView`** — the app's slideshow: the same `RemoteViewerModel`
  over `RAVESlideshowEngine`, profiles (`gallerySlideshowConfig` /
  `videoSlideshowConfig`) and entry points (`startGallerySlideshow` /
  `startVideoSlideshow`) as the `remote-viewer` window, which `TVRootView`
  presents full screen when `activeRemoteViewerOpenRequest` asks for one (as
  `IOSWindowRouter` does on iOS). Started by Play Slideshow above the
  Pictures and Videos grids or Play/Pause on them, Play/Pause in the photo
  viewer, a Local folder's Play Slideshow (the folder and everything under
  it, videos too), and an Albums container's context menu
  (`startContainerSlideshow`). A viewer that starts one closes first and the
  slideshow starts in its `onDismiss`, since one cover can't present over
  another from the root. Only the rendering is tvOS's own: pictures
  crossfade and drift (Ken Burns, dynamic brightness), videos play muted in
  an `AVPlayerLayer` (original, else Matroska remux, else the server's
  transcode; looping when shorter than the interval), animated pictures
  through `TVAnimatedImageView`, 3D is off. Remote: left/right previous/next,
  Play/Pause, Select for the profile's display settings (pause, clock, Ken
  Burns, interval; saved to the profile through the model's `display*`
  setters), Menu closes those, then the slideshow. DEBUG
  `-UITestDefault tvAutoStartSlideshow=1` starts the Pictures slideshow on
  launch. Both it and `RemoteViewerWindowView` build the model with
  `RemoteViewerModel.open` (`Views/Remote/RemoteViewerModel+Opening.swift`);
  tvOS passes a 4K cap and no 3D.
- **`TVAlbumsTabView`** — the same `MediaContainer` grid and
  `AppModel.applyContainer(_:isVideo:)` the visionOS/iOS Albums tab uses;
  switches the tab selection to Pictures/Videos afterward instead of a
  window-model field. While browsing Local it shows the folder tree instead
  (`TVLocalFolderView`, `Views/TV/TVLocalFolderBrowserView.swift`): the
  Pictures/Videos switch picks Documents/Photos or Documents/Videos, and each
  folder is a page pushed on the tab's `NavigationStack`
  (`TVLocalFolder` values), so Menu goes back up a level where
  `LocalFolderBrowserView` has an Up tile and breadcrumbs. Subfolders come
  first, then the folder's pictures and videos; a picture opens
  `TVPhotoViewerView` over the folder's pictures, a video
  `TVVideoPlayerView`. Listing is `LocalMediaSource.folderContents(of:)`, the
  Local source's own file typing. Verified in the simulator with nested
  folders seeded into the app container.
- **`TVFilmsTabView`** — Jellyfin search over the existing `FilmSession`,
  presenting `FilmPlayerView` unchanged. `FilmPlayerView` already has a real
  `#elseif os(tvOS)` branch (added alongside the visionOS/iOS ones): the
  picture only, no `FilmStageView`, and a `Slider`-free transport
  (`TVFilmTransport`, `Views/FilmPlayer/FilmPlayerView.swift`).
  Atmos object audio plays through RAVEFilm's `FilmPhaseStageView`
  (RAVESDK's `RAVESpatialAudio`, a PHASE stage), not RealityKit's
  `FilmStageView`: PHASE is one of the engines the system gives AirPods
  head tracking and the listener's personalized spatial audio profile to,
  and RealityKit isn't. Both need entitlements
  (`com.apple.developer.coremotion.head-pose`,
  `com.apple.developer.spatial-audio.profile-access`), which only the tvOS
  profile ("my atv prof") carries; iOS/visionOS stay on the wildcard profile
  on purpose (the VisionVNC app identity breaks Now Playing there). Output
  is forced binaural: on a HomePod mini stereo pair PHASE's automatic mode
  chose plain panning, which heard as stereo. Apps can't send real Atmos
  (AVAudioEngine and PHASE output is ≤ 7.1 PCM; only AVPlayer passes EAC3
  JOC through), and an AirPlay HomePod pair offers the app 2 channels
  anyway. The transport's Sound button opens `TVFilmSoundSettings` (room
  preset, reverb, room size, bass, head tracking, picture offset), saved
  by `FilmSession.saveSound()`. Measured with the FilmLabTV bench
  (`TVLab/`, `-FilmAudio 1`, and `-SpatialProbe 1` for the engine
  comparison): the Dolby demo plays with 12 elements, no underruns, and
  the picture within ~20 ms of the sound (AirPlay and AirPods Max).
  While the player shows it claims Now Playing (RAVEFilm's
  `FilmNowPlaying`, with a non-mixable session from
  `AudioSessionConfig.configureFilmPlayback()`): without that, an AirPods
  pause press went to Music, which took the session and silenced the
  film. The PHASE engine pauses with the film, because tvOS picks
  play-or-pause for the remote/AirPods from whether the app makes sound.
  The stage rebuilds after interruptions and output-device changes
  (pausing when the output goes away), and recentres on every resume and
  on the transport's Recenter button. Show Objects overlays
  `FilmObjectMapPanel` (top and front views, overhead count).
- **`TVSettingsView`** — a remote-friendly subset of `SettingsTabView`,
  laid out like the tvOS Settings app (which `SettingsTabView` now copies):
  a short top page of rows showing their current value (Device Setup,
  Library Source, the servers, Cache, Developer), each opening its own
  page. The Stash page is the shared `StashServerSection`. No display
  adjustments, depth models, or Backup import/export (no Files app on tvOS
  to pick a file from or save one to). Two tvOS rules the pages follow,
  both learned on hardware: **no `Picker`** — its default style pushes a
  list that stalls on a blank page inside the tab bar ("_UIReplicantView
  as a subview of UIHostingController.view"), and its menu style is a pill
  sized to its label that focus skips from the tab bar and can't move past
  — so choices are full-width checkmarked rows; and **no trailing buttons
  in a row** (Clear, Sign Out), which moving down the list never reaches.
  `CacheSettingsSection`, `NextcloudSettingsSection` and
  `JellyfinServerSection` have `#if os(tvOS)` branches for both. Disabled
  rows can't take focus either, so an all-empty cache list ends focus at
  Cache Size. **A tab appearing or disappearing rebuilds the other tabs'
  content** (the Library tab shows up once Jellyfin is configured), taking
  view `@State` with it: with `.tag`/`.tabItem` tabs a pushed Settings page
  went blank with no way back. `TVRootView` uses `Tab(value:)`, which stops
  the blanking, and Settings keeps its navigation path and the setup
  receiver (in `DeviceSetup`, ended when the page leaves the path) rather
  than in `@State`, so a rebuild lands on the same page. (`Tab.hidden` would avoid the rebuild but is unavailable
  on tvOS.) DEBUG `-UITestDefault tvSettingsInitialPage=<page>` opens a
  Settings page directly; with it, a setup transfer can be driven in the
  simulator by decoding the QR code from a `simctl io` screenshot with
  `RAVESetupQRCode.codes(inImageData:service:)` and sending from a Mac
  harness.
- **Device Setup** (`Services/DeviceSetup/`, RAVESDK's
  `RAVEDeviceSetup`; Apple TV only until 2026-10-20, now any platform to
  any other) — Settings → Device Setup shows a QR code
  (`DeviceSetupReceiveView`; elsewhere under Show Setup Code); Hypnos on
  another device sends its server addresses and credentials to it,
  encrypted to the key in the code: the iPhone/iPad Camera opens the
  code's `hypnos://setup` link, and Settings → Device Setup → Scan a Photo
  of the Code works on every platform but tvOS
  (`DeviceSetupSettingsPage`, then `DeviceSetupSendSheet` to pick servers).
  Neither route asks for camera or photo access. `DeviceSetupPayload` is
  what travels — Stash URL and API key, Nextcloud URL, user, app password
  and root, Jellyfin server, API key and signed-in session
  (`JellyfinAuth.install`) — deliberately not `SettingsBackup`, which
  leaves every secret out. The keys are copied, so each server lists the
  TV and the sender as one device. Needs `_hypnos-setup._tcp` in
  `NSBonjourServices` (Info.plist). `Packages/NextcloudMedia/Package.swift`
  now declares `.tvOS(.v26)` (2026-09-24) — an undeclared platform gets
  SwiftPM's ancient default deployment floor, not an excluded one, so
  linking the package from the tvOS target needs the explicit entry.
- **Default library source** (`AppModel.defaultTVLibrarySource`, `#if
  os(tvOS)`) — applied only when nothing is persisted yet (a fresh install):
  Stash if configured, else Nextcloud, else Photos when it's actually
  readable, else Local. This is tvOS-only because the general default
  (`.stash`) predates the setting and exists only to keep an *existing*
  non-tv install's behavior unchanged — tvOS has no such installed base
  to preserve, and Apple TV commonly has no iCloud Photos library at all
  (see Known gaps), so landing a fresh install on an empty, denied Photos
  tab would be a worse first impression than Local. A choice, once made
  (including the user's own), is still persisted exactly as before.
- **Photos on tvOS** — every `PHImageManager` request in
  `PhotosAssetStore` already sets `isNetworkAccessAllowed = true` (images,
  thumbnails, video) regardless of platform, since tvOS keeps almost
  nothing locally and every one of those requests may need to pull from
  iCloud Photos; no tvOS-specific change was needed there. What tvOS did
  need is **`TVPhotosLibraryStateView`** (`Views/TV/`) — the Pictures/Videos
  tabs' empty state when the Photos source is undetermined, denied, or
  genuinely empty, with the fix named explicitly ("enable iCloud Photos in
  Settings → Users and Accounts → iCloud on this Apple TV") rather than the
  visionOS/iOS `PhotoLibraryStateView`'s touch-shaped inline server form.
- **VP9 decoding**: `HypnosApp.init` calls
  `VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)` once,
  guarded `#available(tvOS 26.2, *)`, matching the spike in
  `TVLab/FilmLabTV/YouTubeLab.swift`. Without it AVFoundation can't decode
  VP9 at all, in the remuxed WebM/MKV or a server's VP9 HLS — there is no
  WebKit fallback to decode it another way.
- A DEBUG-only launch argument opens `TVRootView` straight to a given tab —
  `-UITest -UITestDefault tvInitialTab=Videos` — reusing the existing
  `-UITestDefault key=value` mechanism (`Support/UITestingConfiguration.swift`)
  rather than inventing a second one. There is no XCUITest driving tvOS
  (`HypnosUITests` stays visionOS-only) and `simctl` has no remote-button
  injection of its own. **The Xcode MCP's device interaction does press the
  remote** on a tvOS simulator (`DeviceInteractionStartSession`, then
  `DeviceInteractionSynthesize` with `r up|down|left|right|select|menu|playpause`,
  several per command, and `sender keyboard kbd <text>` into a focused text
  field); its hierarchy marks the `Focused` element. Every feature on
  `tvos-parity` (2026-10-25) was driven that way. Holding Select (context
  menus) isn't available there.
- **Remote and focus gotchas** found doing that:
  - An `.onMoveCommand` takes the arrows of everything *inside* the view it
    is on, even when its handler ignores them, so focus can't move between
    buttons in a panel laid out as its descendant. Put such a panel in an
    `.overlay` applied *after* the command modifiers (a sibling), as
    `TVPhotoViewerView`'s info panel and `TVSlideshowView`'s settings are.
  - A view that stops being `.focusable` while a panel opens leaves focus
    nowhere; give the panel's first control focus explicitly (`@FocusState`
    set on appear, one runloop later).
  - An `.alert` attached to a page that a pushed page covers never shows:
    attach it to the page with the button.
  - A control off to one side of a grid is skipped by focus moving down from
    the tab bar; wrapping its row in `.focusSection()` makes it reachable
    from anywhere above or below (`TVSlideshowButton`).

## Auth (all platforms, found via tvOS testing)

"Authenticate every AVFoundation path" (commit ea220b7, `MediaAuthorization`)
holds on tvOS the same way it does everywhere else — `TVVideoPlayerView`
builds its `AVURLAsset` through `MediaAuthorization.shared.asset(for:)` — but
testing it against `scripts/dev-stash.sh auth` surfaced a real,
**pre-existing, all-platform** bug: `StashAPIClient.query` unconditionally
sent `Authorization: Bearer <apiKey>` for a plain Stash API key, which real
Stash's session middleware (`pkg/session.ApiKeyHeader`/`ApiKeyParameter` in
Stash's own source) rejects outright with a 401 — verified directly against
the dev instance (`ApiKey: <key>` header and `?apikey=` query param both
succeed; `Authorization: Bearer <key>` is a flat 401). `MediaAuthorization`
itself already had this right (`updateStashMediaCredential` registers
`.queryParam(name: "apikey", …)` for a plain key), so **stream/image URLs
worked while every GraphQL browse call silently 401'd** — this is exactly
what "the owner's real Stash now requires login" would have hit on any
platform, not just tvOS. Fixed to mirror `updateStashMediaCredential`'s two
cases: a plain key now sends the `ApiKey` header; a manually-pasted
`Bearer …` value (the existing escape hatch for a reverse proxy in front of
Stash — Cloudflare Access, Authelia, …) still goes out verbatim as
`Authorization`.

`scripts/dev-stash.sh auth [user pass]` (default `dev`/`dev`) turns login on
for the dev instance — `configureGeneral(username:password:)`, a form-POST
to `/login` for a session cookie, then `generateAPIKey` — so the app's
authenticated path has something to test against. The key is written to
`$root/config/dev-api-key.txt` and **never printed**; read it from that file
when configuring a test run (e.g. `-UITestDefault stashAPIKey=$(cat …)`).
That launch argument round-trips through `KeychainStore`'s existing
UserDefaults→Keychain migration (`AppModel.init` already calls
`KeychainStore.migrateFromUserDefaults(legacyKey: "stashAPIKey", …)` before
reading it) — no new plumbing needed, but the app's build **must be signed**
(the default ad-hoc simulator signing is enough; `CODE_SIGNING_ALLOWED=NO`
is not) or every Keychain call fails with `errSecMissingEntitlement`
(-34018), silently leaving the API key unset.

**Credentials are matched by host, and Stash and Jellyfin often share one.**
Behind a reverse proxy (`host/stash`, `host/jellyfin`) the Stash
`.queryParam("apikey")` credential was appended to every Jellyfin stream URL,
and Jellyfin 10.11 reads it as its own `ApiKey` (ASP.NET query keys are
case-insensitive), prefers it over `api_key`, and 401s the HLS playlist —
AVPlayer reports only `NSURLErrorDomain -1013`. `FilmSession` now registers
its server with `MediaAuthorization.excludeCredentials(under:owner:)` (from
`AppModel.init` too, for restored windows), and the macOS `-LibraryHarness`
replays every routed stream with a fake same-host Stash key both applied and
excluded, so this shows up as a `FAILED`/`playing` pair rather than a silent
blank player. `127.0.0.1` hosts both dev servers, so the dev setup has the
same layout.

## What's excluded, and why (capability flags + fencing)

`PlatformCapabilities` (`Support/PlatformShims.swift`) — visionOS-only
still means visionOS-only on tvOS: `supportsSpatial3D`,
`supportsImmersiveSpaces`, `supportsMultipleWindows`, `supportsStereoVideo`
(the windowed-stereo pseudo-3D pipeline — meaningless on a flat TV even
though it needs no immersive space) and `supportsWindowResizing` are all
false there, exactly as they already are on iOS; shared views that branch on
them need no tvOS-specific change. `deviceFamilyName` adds an `Apple TV`
case.

Whole-file or whole-feature `#if !os(tvOS)` fences, mirroring the iOS
pattern in the main CLAUDE.md:

- **Settings → Backup** (`SettingsBackupDocument`'s `FileDocument`
  conformance, and the `fileExporter`/`fileImporter`/`.settingsBackupImport`
  call sites in `SettingsTabView.swift` and `SettingsBackupImport.swift`) —
  no Files app / document picker on tvOS.
- **The Share button** (`ActivityViewController`/`ActivityHostController` in
  `Services/ShareSheetHelper.swift`, and its call sites in
  `PhotoOrnamentView`/`VideoOrnamentsView`) — no `UIActivityViewController`
  on tvOS, no AirDrop/Files/Messages target for a Siri Remote UX to hand a
  file to either.
- **WebKit-only files** (already `#if canImport(WebKit)` since commit
  f4f914e: the web video player, animated GIF/WebP/JXL views, WebM
  thumbnails) — every *caller* of the types they declare
  (`PhotoDisplayView`'s animated-image tiers, `RemoteViewerWindowView`,
  `VideoWindowView`, `VideoQuickLookView`, `ThumbnailGenerator`'s WebM poster
  path) is gated the same way, with
  a Metal/native fallback or a static first frame in place of the animation.
  **There is no WebKit fallback on tvOS, full stop** — the TV UI animates
  GIF/APNG/WebP with ImageIO instead (`TVAnimatedImageView`), an animated JXL
  shows its first frame, and a video whose format needs WebKit to decode
  plays through the Matroska remux or the server's transcode, or not at all.

`Support/PlatformShims.swift` gained same-name stand-ins so the touch-only
SwiftUI list above compiles out of call sites that belong to visionOS/iOS-only
screens, without duplicating those views:

- `.selectableText()` → `.textSelection(.enabled)` elsewhere, no-op on tvOS.
- `.roundedTextFieldStyle()` → `.textFieldStyle(.roundedBorder)` elsewhere,
  `.textFieldStyle(.plain)` on tvOS.
- `.popover(isPresented:content:)`, `#if os(tvOS)`-only overload standing in
  as a `.sheet` — scoped to exactly the shape every call site uses so it
  can't shadow or ambiguate SwiftUI's real (defaulted-parameter) `popover` on
  iOS/visionOS.
- `platformDisclosureGroup(content:label:)` (a free function, not a `View`
  extension — `DisclosureGroup` is a concrete type used as a value, not a
  modifier chained off `self`) — the real `DisclosureGroup` elsewhere, an
  always-expanded `VStack` on tvOS.
- `hidesStatusBar` gained a tvOS branch (no status bar there either, nothing
  to hide) alongside its existing visionOS/iOS ones.

Remaining `Slider`/`DatePicker`/`DragGesture`/`Gauge`/
`navigationBarTitleDisplayMode`/`UIPasteboard` call sites are wrapped
`#if !os(tvOS)` individually at each site (`FiltersTabView`,
`VisualAdjustmentsPopover`, `Video3DSettingsSheet`,
`GPUMemoryMonitorView`, `VideoControlBar`, `MediaDetailSheet`,
`DepthCacheSettingsView`/`DepthPipelineSpikeSection`, `ContentView`,
`Views/IOS/IOSRootView.swift`) — all belong to visionOS/iOS-only screens the
tvOS root UI never presents, so the tvOS branch is dead code kept only to
satisfy the compiler. `CacheBudget.volumeStats()` falls back to the plain
`volumeAvailableCapacityKey` on tvOS (`volumeAvailableCapacityForImportantUsageKey`
doesn't exist there).

## Read-only boundary and Handoff (decided 2026-12-03)

**Apple TV stays mostly read-only.** `Support/MutationPolicy.swift` is the one place the line is drawn:
`MutationPolicy.allowsDestructiveChanges` is false on tvOS. Ratings, Watched and Favorite stay (reversible personal
toggles), and so do the device's own settings, caches and saved filter views (local preferences). Gone on tvOS:
deleting anything (Stash, Photos, Local files), Stash edits and activity counters, Jellyfin playlist and metadata
edits, and Intro Skipper's install/restart/analysis on the server. It is checked twice: the UI hides the control, and the
mutating entry points call `MutationPolicy.require()` (`StashAPIClient`, `JellyfinMusicAPI`, `IntroSkipperSetup`,
`MediaQuickActions.delete`), so a missed menu, a debug endpoint or a link can't get through. A new mutating call on any
shared path must do the same. Judgment calls: activity counters (O counter) count as data, so they are off.

**tvOS has no Apple Handoff** (documented for iOS, watchOS, macOS and visionOS only), so none of `LibraryHandoff` runs
here. Its replacement is the user's own server, `Services/Handoff/ServerHandoff.swift` and the plugin's `Handoff`
routes (`JellyfinPlugin/README.md`): every player (`PlayerHandoff`, in `TVVideoPlayerView` and `FilmPlayerView` too)
publishes what it plays every 10 s, and `ContinueElsewhereRow` at the top of the Library home offers what the user's
other devices are playing: a Library title resumes from the server position, anything else (YouTube, Stash, streams)
reopens from its `hypnos://` link. Automatic, with a switch in Settings → Jellyfin (`handoff.server.enabled`). Presence
is not library data, so `MutationPolicy` allows it. `refreshesLibraryOnForeground()` also reloads the Library when the
app returns to `.active`.

**Gaps against iOS** (2026-12-03 inventory; sleep timer, equalizer, subtitles, AI captions, On This Device and Device Setup
are all already here): the Library's **Music** section (the engine is portable, the views are touch-shaped: a
remote-first design is its own project), Settings → Backup (no `fileExporter` on tvOS), and the visionOS/iOS viewer
settings pages the tvOS viewers don't read. Excluded by the read-only rule: library management, Get Info, playlist editing.

## Known gaps

- **Animated JPEG XL** — shows its first frame (ImageIO doesn't animate it;
  GIF, APNG and WebP do animate).
- **Photos as a library source** may have little or nothing to show on a TV
  that has never had a personal camera roll in the way iOS/visionOS do;
  Stash and Local remain the practical sources. It works end to end when
  iCloud Photos *is* on for the signed-in account (network access is always
  allowed — see above), and the empty/denied states point at
  Settings → Users and Accounts → iCloud rather than showing a bare "no
  photos" message.
- **tvOS has no XCUITest coverage.** `HypnosUITests` stays visionOS-only;
  the DEBUG launch arguments above and the Xcode MCP's remote presses are
  how the tvOS UI is driven.

## Icon

`Assets.xcassets/AppIcon.brandassets` — tvOS's layered-image-stack format
(`App Icon.imagestack`, three fully-opaque Front/Middle/Back layers — a
partially-transparent layer fails validation — plus a `Top Shelf Image`),
derived from the same flattened 1024×1024 source the iOS `AppIcon.appiconset`
uses. A simple, valid set; no per-layer parallax art was made.

## Testing the Jellyfin Atmos Objects plugin: use the dev instance

**Never point the plugin, tests or agents at a real Jellyfin server**, same
rule as Stash (see main CLAUDE.md). `scripts/dev-jellyfin.sh up` runs a
disposable Jellyfin 12.2 in Docker at `http://127.0.0.1:8097` (loopback
only), builds `JellyfinPlugin/Jellyfin.Plugin.AtmosObjects` and installs it,
completes the first-run wizard (user `dev`/`dev12345`), creates a Movies
library, and mints an API key written to `config/dev-api-key.txt` under
`$HYPNOS_DEV_JELLYFIN_DIR` (default `~/.local/share/hypnos-dev-jellyfin`) —
chmod 600, never printed. `reset` wipes config/cache and redoes all of
that; `down`/`rm` stop it or delete everything.

`scripts/dev-jellyfin.sh native up|reset|down|rm` runs the same instance on
Jellyfin's macOS build instead, at `http://127.0.0.1:8098` under
`$HYPNOS_DEV_JELLYFIN_NATIVE_DIR` (default
`~/.local/share/hypnos-dev-jellyfin-native`), for the two things the Linux
container can't do: VideoToolbox picture tiers and MV-HEVC `Spatial/`
streaming. It downloads the pinned 12.2 arm64 tarball once, signs its
apphost ad hoc (unsigned, it is SIGKILLed at launch), writes a loopback-only
`network.xml` before the first start, uses jellyfin-ffmpeg's pinned portable
macOS build (the tarball ships none; Homebrew's ffmpeg lacks the
`tonemap_videotoolbox`/`tonemapx` filters the plugin converts Dolby Vision
profile 5 with) and the macOS
truehdd, builds `vergence` from `../vergence`'s committed HEAD into its own
folder, and adds `$HYPNOS_DEV_JELLYFIN_SPATIAL` (default
`~/Downloads/IMG_0664.MOV`, a Vision Pro recording; Jellyfin titles it from
its own metadata) to Movies. Both instances can run at once.

Seeds a Movies library from `$HYPNOS_DEV_JELLYFIN_DEMO` (default
`~/Downloads/DolbyElement4K_VisionAtmos.mkv`, the public Dolby Atmos demo —
TrueHD + EAC3/JOC tracks over the same UHD HEVC video) with three items, one
per plugin code path:

- The demo itself, bind-mounted read-only — has both tracks, so
  `AtmosSceneService.GetState` picks TrueHD (see the "Two source formats"
  note in `JellyfinPlugin/README.md`).
- `DolbyElement-EAC3Only.mkv` — the demo remuxed to drop the TrueHD stream
  (`ffmpeg -map 0:0 -map 0:2 -c copy`), forcing the plugin onto the
  EAC3/Cavern path.
- `NoAtmosTest.mkv` — an ffmpeg-generated H.264 + plain (non-JOC) EAC3 5.1
  clip, for the "no Atmos objects" → 422/`unsupported` path.

**Naming gotcha, lost an hour to this once:** don't name a seeded item
ending in `-clip`, `-sample`, `-trailer` or any other Kodi/Jellyfin "extra"
suffix — such a file is filed as an *extra* of some other item instead of a
standalone `Movie` and never appears in `/Items` at all, with no error
logged anywhere. `NoAtmosTest.mkv`'s name is deliberately plain because of
this.

truehdd (`JellyfinPlugin/truehdd/`) only ships a macOS binary, which can't
run inside the (Linux) container, so the script also builds a **second,
Linux truehdd** — same already-patched checkout, inside a throwaway
`rust:1-bookworm` container. Two things about that build are worth knowing
if it ever needs touching again:
- **`cargo build --release` reliably gets SIGKILLed** compiling the
  `truehd` lib crate for `aarch64-unknown-linux-gnu` at this rustc version
  (1.98.1) — confirmed independent of `evo-protection`/hmac/sha2,
  independent of opt-level (1/2/3 all fail), and independent of available
  memory (still fails at 12 GiB). The same source's release **macOS** build
  (`truehdd/build.sh`) is unaffected. Looks like an LLVM/rustc backend bug
  specific to that target at that toolchain version. A plain **debug** build
  (opt-level 0) compiles fine and is what the script uses — slower than
  release, but this is only ever used to prove the TrueHD path still works
  end-to-end, not to measure its speed.
- Even the debug build needs more memory than colima's shared default
  profile (2 GiB) has, and that profile is shared with other running local
  containers (dev-stash, etc. — see `~/CLAUDE.md`'s rule on not disturbing
  other running work). So the script spins up a **second, throwaway colima
  profile** sized generously (8 GiB) just for this one build, talks to it
  directly via `DOCKER_HOST=unix://.../docker.sock` (not `docker --context`,
  which was seen to race and fail right after `colima start` returns), and
  deletes the profile again afterward. The binary itself is cached on the
  host at `$root/truehdd/truehdd`, so this whole dance only runs once.
- `colima delete` of that profile leaves docker's current context pointed at
  the nonexistent `/var/run/docker.sock` instead of restoring `colima` (the
  default profile's context) — the script explicitly restores it, since
  every later `docker` call in the script would otherwise fail.

Jellyfin's own startup-wizard endpoints (`/Startup/*`) are flaky for a few
seconds right after `/health` first turns 200 and right after
`/Startup/Complete` — a `POST /Startup/User` has been seen to 404, and a
subsequent `AuthenticateByName` with the exact password just set has been
seen denied, in each case only for a few seconds. The script polls
`/Startup/Configuration` before starting the wizard and re-verifies (with
retry) that the user actually landed before moving on, rather than trusting
the first response.

Coordinate mapping and end-to-end verification against this dev instance
(TrueHD vs EAC3, elevated-object positions, decode speed) are written up in
`JellyfinPlugin/README.md`.

### Library feature dev data (movies, a TV show, genres, watch state)

Beyond the three Atmos-plugin items above, `seed_synthetic_library` (called
from `seed_media`) seeds a second, fully offline slice of the same instance
for the Library feature: four more movies (`Crimson Tide Station`/Action,
`Paper Moon Diner`/Comedy, `The Quiet Ledger`/Drama, `Wide Static Field`/
Sci-Fi — deliberately a WebM/VP9 mux, since AVFoundation can't parse that
*container* at all regardless of codec, so this is the one item guaranteed
to force Hypnos's HLS-transcode fallback rather than direct play: Library
titles don't go through the on-device Matroska remux) and one
series, **Nebula Drift** (2 seasons × 3 episodes). Each gets a real Kodi-style
NFO (`write_movie_nfo`/`write_tvshow_nfo`/`write_episode_nfo`) plus generated
poster/fanart/logo art (`gen_art`) — shaped like real artwork so the
Library UI can be judged against it: a soft *textless* backdrop (real
fanart has no title; the logo carries it), a poster with its title at the
bottom, and a white-on-transparent clear logo. Jellyfin serves the logo's
alpha intact (verified; an earlier note here claimed it flattened alpha
onto white, which was wrong). A `.art-v2` stamp file in each item folder
regenerates art from the older flat-title-card version. Rendered with
ImageMagick's `magick`, not ffmpeg's `drawtext`: **this Homebrew ffmpeg build
has no libfreetype/drawtext support** (`No such filter: 'drawtext'`), even
though `freetype` is installed as a separate formula — confirmed directly,
so don't reach for ffmpeg text overlays here again without checking first.
Movies live under `data/movies/<Title> (<year>)/`, the show under
`data/tvshows/Nebula Drift/Season 0N/`.

Two libraries are created (not one): **Movies** scoped to `/media/movies`
and **TV Shows** scoped to `/media/tvshows`, both with
`EnableInternetProviders:false` — a single library rooted at `/media` (the
original shape, before the TV library existed) would otherwise try to
interpret every episode as its own movie. With providers off, local NFO is
the *only* metadata source in this whole instance; nothing here ever calls
out to the internet.

After the scan-completion wait, `seed_collection_and_watch_state` (idempotent
— safe on every `up`, not just first-time setup) creates a **BoxSet**
("Station Saga", grouping Crimson Tide Station + The Quiet Ledger) and seeds
watch state for the dev user: The Quiet Ledger marked fully played
(`POST /Users/{id}/PlayedItems/{id}`, which works fine against a plain API
key), Crimson Tide Station and Nebula Drift S1E1 left ~35%/~50% through via
`report_partial_progress` — the real `/Sessions/Playing` → `.../Progress` →
`.../Stopped` sequence `JellyfinLibrary`'s progress reporting uses, so this
doubles as a standing proof that call sequence actually moves watch state.

**Two real findings from getting that sequence to work, both worth knowing
before touching progress reporting again:**

- **`/Sessions/Playing*` silently no-ops against a plain admin-issued API
  key.** Confirmed directly: sending the exact same start/progress/stopped
  sequence with `X-Emby-Token: <api key>` left `PlayCount`/
  `PlaybackPositionTicks` completely unchanged (no error, just nothing
  happened), while the identical calls with a real `/Users/AuthenticateByName`
  session token worked. Jellyfin's session manager looks up an actual session
  object for the caller, and a bare `/Auth/Keys`-issued key doesn't have one
  the way a signed-in session does. `report_partial_progress` therefore
  authenticates its own throwaway session (`session_token()`) rather than
  reusing `$key`. **This is not just a seeding-script quirk** — it means a
  Hypnos install configured with only a Jellyfin API key (no sign-in) will
  see the same silent no-op for real playback-progress reporting; username/
  password sign-in (`JellyfinAuth`) isn't just a nicety, it's what makes
  progress sync work at all.
- **`MinResumeDurationSeconds` defaults to 300 (5 minutes).** Any item
  shorter than that — every synthetic clip here, all well under a minute —
  never gets a resume point or a partial `PlayedPercentage` no matter what
  position is reported; Jellyfin just marks a stopped item fully played
  instead once you cross its own small minimum. Confirmed directly (a 35%
  stop report left `PlaybackPositionTicks: 0, Played: true` at the default,
  a real 35% at `MinResumeDurationSeconds: 3`). `setup_and_scan` lowers it via
  `PUT /System/Configuration` on every `up`, so Continue Watching/Next Up
  have something to show against these short clips.

### Watch state, Up Next and Skip Intro (2026-10-08)

- **Every Library screen reloads on `LibraryWatchState.shared.revision`**,
  which bumps once a stop report has *landed* (and after played/favorite
  toggles), never on a player closing: the stop is sent from a Task as the
  player goes away, so a reload keyed on the close read the old position.
  That was the "Up Next resumes from where I started, not where I stopped"
  bug, and the non-tvOS home never reloaded at all. `LibraryPlayback.play`
  waits for any in-flight stop (`settled`) and re-reads the item from the
  server, and a video window's `startSeconds` (a snapshot, replayed by scene
  restoration) is likewise replaced by the server's resume point.
- **Up Next** (`JellyfinLibrary.upNext`) is ordered by when each show was
  last watched (an extra played-episodes query supplies the date NextUp's
  unwatched episodes lack), one entry per show. **New Episodes** lists
  recently added episodes of followed shows past the viewer's place.
- **Skip Intro / Credits** come from `GET /MediaSegments/{id}` (Jellyfin
  10.10+, empty without a provider plugin such as Intro Skipper), falling
  back to chapters named like an intro/recap/credits. `MediaSegmentSkipper`
  drives every player; tvOS uses `AVPlayerViewController.contextualActions`,
  which after a skip offers "Undo Skip …" for 10 s (a segment undone isn't
  offered again).
  The dev seed's `Nebula Drift S01E04` ("Cold Open", 40 s) carries Recap /
  Intro / Chapter 3 / End Credits chapters, and the 3D `Twin Horizon` has
  Intro (0-8 s) / End Credits (22-30 s), for checking the button under a
  stereo picture. The log line "No skippable segments: MediaSegments …"
  says why a title offers none. The macOS `-LibraryHarness`
  checks its segments, Up Next ordering and the fresh-resume path.
- **Getting a server markers** (2026-10-20): stock Jellyfin makes none, so
  without a provider plugin only files with named chapters skip (Archer on
  the user's server does, House M.D.'s "Chapter 1…6" doesn't).
  `IntroSkipperSetup` reads the server's plugin list and, for an admin,
  installs Intro Skipper through the server's own API (add the
  `intro-skipper.org/manifest.json` repository, `POST
  Packages/Installed/Intro Skipper`, then `System/Restart`, then optionally
  its `IntroSkipperDetectSegmentsTask` rather than waiting for its nightly
  run). `SkipMarkersSection` (under Settings → Jellyfin, all platforms) is
  the UI; `SkipMarkersHint` offers it on a series page whose Play episode
  has no markers. **The app itself never calls a third-party service** (no
  IntroDB lookups the way Infuse does): the install's confirmation says the
  *server* downloads from intro-skipper.org and GitHub. The harness reports
  the status, and with `HYPNOS_HARNESS_INTRO_SKIPPER_INSTALL=1` runs
  install → restart → analyse on the dev server.

### Library UI: driving it without a remote or taps

DEBUG-only `-UITestDefault` hooks, to land on a page without walking there
with remote presses (which the Xcode MCP's device interaction can send, see
above):

- `tvLibraryAutoOpenItemId=<id>` (tvOS) / `libraryAutoOpenItemId=<id>`
  (visionOS, iOS, macOS): push that item's detail page on launch.
- `tvLibraryScrollToShelf=N` (tvOS): scroll the home screen to shelf N, or
  a series detail page to its season/episode rows.
- `tvLibraryAutoPlay=1` (tvOS, with the auto-open): press Play on the
  detail page — the resume seek and next-episode autoplay are verified this
  way.

Pair them with `HYPNOS_DEV_JELLYFIN_SIGNIN_USER`/`_PASS` (env, `SIMCTL_CHILD_`
prefixed for `simctl launch`) and `-UITestDefault
filmPlayer.jellyfinServer=http://127.0.0.1:8097`. On iOS also pass
`-UITestDefault hasCompletedWelcome=1`, or the onboarding card covers the
app. For a macOS run, build with a throwaway
`PRODUCT_BUNDLE_IDENTIFIER` so `-UITestDefault` writes land in a disposable
container rather than the real app's settings.

## Where the tvOS notes are

The tvOS-specific root UI (`Views/TV/`), the all-platform auth bug tvOS
testing surfaced, the capability-flag/`#if !os(tvOS)` fencing, known gaps,
the tvOS icon format, and the disposable Jellyfin dev instance + Library
feature seed data are all documented in
`.claude/rules/hypnos-tvos-port.md` (auto-loads (Claude Code only) when touching `Views/TV/`,
`TVTab.swift`, `TVLab/`, `JellyfinPlugin/`, or `scripts/dev-jellyfin.sh`).
