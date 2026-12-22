# Quest UI redesign

Spec for bringing the Quest port to feature and UI parity with the visionOS app, built on Meta's UI Set,
Layout SDK and Spatial SDK. Several agents implement it in parallel: §10 says who owns which files and §11 the order.

Audited 2026-12-22 at `f965e3f2` (branch `quest-ui`) in Meta Spatial Simulator against the disposable Stash and
Jellyfin fixtures. Screenshot numbers below are files in `/Users/ixion/Projects/Hypnos/build/quest-audit/`. That folder is git-ignored: copy anything you
need to keep before the worktree is removed.

## 1. What the product is, and what that means for the UI

1. **Accurate picture and sound reproduction, and playing nearly any format.** The UI says what the file is, what is
   actually playing, and why they differ. Nothing is downgraded without saying so (§5).
2. **AI 3D (2D to 3D) is foundational**, for photos, slideshows and video. It has a permanent, visible control with
   states, never a toggle buried in a menu (§6).
3. **Parity with the Apple app**: same destinations, same one level of navigation, same words.
4. **Meta-native**: UI Set components, UI Set theme and icons, Layout SDK windows, Spatial SDK for passthrough. No
   default Material 3 look and no purple.

## 2. Defects in the current build

H = blocks normal use or breaks principle 1/2, M = wrong or misleading, L = polish.

### Shell and navigation
| | Sev | Defect | Evidence |
|---|---|---|---|
| N1 | H | Two stacked pill bars (Library's Home/Movies/Episodes/Search above Pictures/Albums/Library/Settings), no icons, about a quarter of the window; poster captions are clipped under them | 09, 12, 17 |
| N2 | H | System Back on a Library page (detail, search, movies) exits the app: no `BackHandler` in `LibraryUI`/`MainActivity` | observed from 16 |
| N3 | H | The "now playing" dock never appears after leaving the player: `PlaybackDock` reads the non-observable static `PlaybackSession.current()` | 20, 21 |
| N4 | M | Settings is a half-width sheet over the page, no scrim, cut off at the bottom, no sign it scrolls | 04–06, 39 |
| N5 | M | Home window declares 1000×720 dp and the player 1280×900 dp; Meta's guidance is to declare 1024×640 dp | dumpsys |

### Library and detail
| | Sev | Defect | Evidence |
|---|---|---|---|
| L1 | H | A series is a dead end: no seasons or episodes, and Play does nothing | 12, 12b |
| L2 | H | Nothing shows or lets you choose audio track, subtitles (except a dialog on Play) or says what format the title is | 17, 23 |
| L3 | M | "Original quality" looks like a setting but starts playback | 17, 19 |
| L4 | M | Hero is a cropped portrait poster in a wide card, no backdrop, "0 min" for short titles, filler text | 09 |
| L5 | M | One poster size everywhere: no landscape Continue Watching lockups, no resume bars or watched marks | 09–11 |
| L6 | M | Movies and Episodes are one horizontal row, not a grid; episodes of different series are mixed with identical stills | 13, 14 |
| L7 | M | Status strings leak into the page ("Choose a title", "Matching titles: 18") | 13–16b |
| L8 | M | Search needs a button press, shows one row, crops posters; no keyboard appeared on focus (recheck on headset) | 15–16b |
| L9 | L | Detail is poster plus text with purple outlined and text buttons; quality and subtitle dialogs are stock Material 3 | 17, 22, 23 |

### Player
| | Sev | Defect | Evidence |
|---|---|---|---|
| P1 | H | No audio, subtitle, quality, chapter or info control | 24 |
| P2 | H | Nothing says how it is playing: no route, codec, HDR or channel readout anywhere | 24 |
| P3 | H | Auto quality steps down with only a toast, and the step is an H.264 + AAC transcode (HDR and surround lost) | code: `PlaybackSession.switchQuality`, `QuestCore` "playback" |
| P4 | H | A playback error closes the player silently (`failed() { finish() }`) | code |
| P5 | M | The playback plan carries no audio stream information at all | code: `QuestCore` "playback" |
| P6 | M | Every play is reported to Jellyfin as `PlayMethod: DirectStream`, transcodes included | code: `QuestCore` |
| P7 | M | Controls sit permanently under the video, no auto-hide | 24 |
| P8 | M | Player uses the default light `MaterialTheme`: white speed menu, captions black on white | 24, 25 |

### Pictures, albums, viewer
| | Sev | Defect | Evidence |
|---|---|---|---|
| V1 | H | AI 3D is one button among six, with no state beyond a small pill; unavailable cases are not explained | 31, 34 |
| V2 | H | The viewer gives the picture about 40% of the window (four rows of chrome); title reads "Picture" | 31 |
| V3 | M | A slideshow is the same page with all its chrome; the adjustments panel stays and narrows the picture | 32, 35 |
| V4 | M | Its own "Stash settings" header button; square crops only, no original-aspect layout, no sort | 30 |
| V5 | M | Albums: one small tile; an open album stacks header, back and search rows; empty text sits bottom-left | 36–38 |
| V6 | L | "Could not load picture." is hardcoded English | code |

### Sign-in, setup, settings
| | Sev | Defect | Evidence |
|---|---|---|---|
| S1 | M | Password field is a Material field beside UI Set fields; Sign in enabled when empty; one generic error | 01, 42, 43 |
| S2 | M | Stash setup: URL field nearly invisible; a bad URL reads "Enter a Stash server URL."; an unreachable server is saved anyway and the error sits at the bottom | 02, 27–29 |
| S3 | M | Device Setup draws with no background over the page; its state test `status.startsWith("Starting")` breaks in de/ja/ru | 07 |
| S4 | H | Settings rows are information cards that do nothing ("Titles: 0"); Sign out appears only for a saved account | 39, 41 |
| S5 | M | Purple Material switches and buttons; `ConvolutionTheme` defines its own purple scheme | 39, `LibraryUI.kt` |

Not defects: the DEBUG dev-launch sign-in is deliberately not persisted; the Spatial Simulator cannot run the
immersive player (26), so everything immersive is a headset check.

## 3. Information architecture

**One navigation level: a side rail** (`SideNavItem`, the UI Set's only navigation component) on the left of the Home
window. It mirrors the Apple tab bar's order and naming (`Views/MainTabCatalog.swift`, `TabBarOrnament.swift`). Everything else is a page pushed onto the current
destination, with Back. There are no second tab bars; segmented controls inside a page change what the page lists,
they do not navigate.

| Rail item | Icon (`Icons.Regular.*`) | Shown | Root page |
|---|---|---|---|
| Pictures | `Image` | always (connect prompt until Stash is set up) | grid |
| Videos | `VideoCapture` | reserved: hidden until a source offers videos (none on Quest yet) | grid |
| Albums | `GalleryFolder` | when the source has albums | album grid |
| Library | `Library` | always (sign-in until Jellyfin is set up) | Home shelves |
| Now Playing | `PlayCircle` (dot while playing) | always | current session |
| On This Device | `Download` | always; becomes **Filters** (segments Filters, On This Device) once Stash filter criteria exist, as on Apple | downloads |
| *divider* slideshow button | `Play` | when Pictures has content loaded (Apple's ornament play button) | starts a slideshow |
| Settings (pinned bottom) | `Settings` | always | sections |

Deliberate differences from Apple: no Windows tab (Horizon manages windows), no music/YouTube, and Pictures and
Library stay visible unconfigured because Quest has no device-library source to fall back on.

**Back and state.** The shell keeps one back stack per destination. System Back pops it; at a root it leaves the app.
Re-selecting the current rail item pops to root. Switching destinations keeps each stack and scroll position.

**Mini player.** While a session exists and no player is in front, a slim bar docks at the bottom of the content area
(title, play/pause, position, "Show"). It reads an observable session (§9), replacing the broken dock.

**Sizes** (Meta: default for landscape apps 1024×640 dp, resizable 320×500 to 1600×960; design at 800×500):

| Window | Declare | Layout rule |
|---|---|---|
| Home | `defaultWidth=1024dp defaultHeight=640dp minWidth=640dp minHeight=500dp` | rail 200 dp expanded at width ≥ 920, else 80 dp collapsed (icons with `contentDescription`) |
| Player | 1024×576 dp | video letterboxed, controls overlaid |

Verify every screen at 800×500, 1024×640 and 1600×960. Keep the player a separate activity: it is the Apple app's
separate video window.

## 4. Design system

### Theme
`ui/theme/Theme.kt`:

```kotlin
UiSetTheme(colorScheme = darkColorScheme()) { MaterialBridge { content() } }
```

- Meta's dark scheme with its default accent. Dark only, like the Apple Library. No custom `Color(...)` literals in
  screens: read `UiSetTheme.colorScheme` (`background`, `surface`, `surfaceVariant`, `accent`, `selected`, `onMedia`,
  `outline`, `divider`, status colors, `progress`).
- `MaterialBridge` maps those into a Material `MaterialTheme` only so leftover Material pieces (progress indicators)
  match. Delete `ConvolutionTheme`. Apply the same theme in `HomePlayerActivity` and `SpatialPlayerActivity`.
- Set `android:windowBackground` to the dark surface: spatial windows are opaque and fall back to it.
- Type: `UiSetTheme.typography` `display` (hero title), `headline` (page title), `title` (section), `label`, `body`,
  `bodySmall`, `caption` (badges, facts). Spacing: `UiSetTheme.dimensions.spacing`; page gutter 24 dp, card gap 16 dp.
- Over pictures and video use the `onMedia` role on a scrim; captions are white on 60% black.

### Shared components (`ui/components/`)

| Component | Built from | Notes |
|---|---|---|
| `NavRail` | `SideNavItem` in a `Column` on `Surface` | `collapsed`, `selected` |
| `ScreenScaffold` | `Surface`, `Text`, `IconButton` | 64 dp header: back, title, actions; content scrolls beneath |
| `PosterCard`, `LandscapeCard`, `AlbumCard` | `Surface(onClick = …)` | poster 132×198, landscape 248×140; resume bar, watched and download badges |
| `Shelf`, `MediaGrid` | Compose lazy layouts | paging callback, keeps scroll |
| `FormatBadge` | pill `Surface` + `Text` | 4K, HDR10, DV 8.1, 3D, 5.1, Object audio, codec |
| `SegmentedRow` | `Button` with `ButtonStyle.Primary`/`Secondary` | UI Set has no tabs or segmented control |
| `SidePanel` | `SpatialWindow` anchored `WindowAnchor.End`, `WindowFallback.Inline` | pickers, info, adjustments (below) |
| `OptionRow` | `TextTileButton(label, secondaryLabel, selected)` | one row per track, quality level, view mode |
| `ConfirmDialog`, `ChoiceDialog` | `BasicDialog` + `DialogAction(destructive=…)`, `ChoiceListDialog` | |
| `SettingSwitchRow`, `SettingChoiceRow` | `Switch`, `Dropdown` + `DropdownItem` | every row has a backing preference |
| `SearchField` | `SearchBar` | debounced 350 ms, no separate button |
| `FormField`, `SecureFormField` | `TextField`; password: `BasicTextField` + `PasswordVisualTransformation` styled from the theme | UI Set `TextField` has no masking parameter |
| `Scrubber` | `Slider(size = SliderSize.Small)` plus a marker overlay | chapters and skip segments |
| `Ai3dControl`, `PlaybackInfoChip`, `PlaybackInfoPanel`, `TrackPicker`, `QualityPicker` | above | §5, §6 |
| `MiniPlayer` | `Surface`, `IconButton` | |
| `EmptyState`, `ErrorState`, `LoadingSkeleton` | `Icon`, `Text`, `LabelButton` | centred; error always offers an action |

Progress bars are Material `LinearProgressIndicator`/`CircularProgressIndicator` coloured from
`colorScheme.progress` (the UI Set ships none). Icon-only buttons get a `contentDescription` and a `Tooltip`.

**Side panels** use the Layout SDK: `SpatialWindow(key, modifier = WindowModifier.size(360.dp, 520.dp)
.anchor(WindowAnchor.End), fallbackStrategy = WindowFallback.Inline) { … }`. Meta's guidance: opaque, at most two
important spatial windows, stable size and anchor. The inline fallback must look right: a right-hand sheet over a
scrim. Don't anchor app windows below the main window: Horizon draws its own control bar there.

**Targets and input.** Every target ≥ 48 dp; transport and Play 60 dp (Meta's recommendation for primary
controls); rail rows keep `SideNavItem`'s standard height, never `dense`. Controllers and hands: thumbstick/swipe for previous/next, long-press for context menus, and keep
UI Set hover indication.

**Strings.** No literals in composables. One file per owner in `app/strings/` (§10). Never "Dolby" or "Atmos" in
user-facing text; say **object audio**. Compose format labels from stream fields, never from Jellyfin's
`DisplayTitle` (it contains those names).

**Test tags.** Every interactive element and state view: `<screen>-<thing>` (`rail-library`, `detail-play`,
`player-audio`, `ai3d-control`). Keep `stash-item-<id>`, `stash-photo-position`, `stash-slideshow-toggle`,
`stash-photo-ai3d`.

## 5. Accurate reproduction (cross-cutting)

### 5.1 Playback info: source versus playing
Mirror the Apple app's model (`Hypnos/Hypnos/Model/PlaybackInfo.swift`, `PlaybackInfoPanel`): route, severity,
reasons, picture, range, audio, source. The logic should be shared in `RAVEMediaCore` (`VideoDynamicRange` and
`VideoPictureFormat` are already there); the core returns **codes**, Android writes the words.

- **Route**: Opening, Direct Play, Downloaded file, Server Remux (video copied), Server Transcode, 3D conversion (the
  plugin's side-by-side stream of spatial video, which also replaces any chosen quality).
- **Severity**: normal; chosen (user capped quality); issue (something failed or fell back). Amber only for issue.
- **Source** (what the file is): container, video codec, profile, bit depth, resolution, frame rate, range
  (`VideoRangeType`, Dolby Vision profile, HDR10+), 3D layout, bitrate; per audio track codec, profile, channels,
  layout, sample rate, spatial format.
- **Playing** (what the headset is doing, from Media3's `AnalyticsListener`): video decoder, decoded size and rate,
  transfer function, presentation (2D, 3D, AI 3D); audio input format and, from `onAudioTrackInitialized`, the
  `AudioTrack`'s real encoding and channel count. So "5.1 → 2.0 PCM" is visible when that is what happens.
- **Range** uses `VideoDynamicRange.describe` with the display's real HDR capability, giving e.g.
  "HDR10 · shown as SDR on this display".
- **Server**: the session's `TranscodingInfo` (`IsVideoDirect`, `IsAudioDirect`, codecs, channels, bitrate,
  `TranscodeReasons`).

UI: a chip at the top right of the player, shown with the controls, three lines at most (route with icon; size · fps ·
range · channels; first reason when not normal). Selecting it opens `PlaybackInfoPanel` in a side panel with Why,
Source, Playing and Server sections. Setting **Playback info**: Always (default, as on Apple) / When something's off /
Never. The detail page shows the predicted line before Play ("Plays as: …"), and the facts it cannot yet know are
left out, not guessed.

### 5.2 Audio tracks, subtitles, object audio
- **Audio picker** on detail and in the player: one `OptionRow` per track, "English" / "E-AC-3 · 5.1 · 640 kbps",
  badges Default and Object audio (`AudioSpatialFormat != None`). Direct play switches in Media3
  (`TrackSelectionOverride`); a server stream restarts at the same position with `AudioStreamIndex`.
- **Object audio is a first-class slot**, not yet implemented on Quest. A track that has it says so as a source fact.
  Until the headset renders objects, its row adds "Objects aren't rendered on this headset yet", and the Playing line
  never says object audio. The UI shows object audio as playing only when the playback layer reports
  `objectsRendered = true`. When it lands it is a variant of that track row, chosen by default, with no new screen.
- **Subtitle picker**: Off, then every track. Text tracks play on device. Tracks that can't (image subtitles) stay
  listed, disabled, with the reason; if burn-in is offered it is a separate row saying "server converts the video".
- Preferred audio and subtitle languages are settings and preselect the rows.

### 5.3 Quality: never silent
- Levels and labels are the shared `LibraryStreamQuality`: Auto, Always Direct Play, 4K·40 … 480p·1.5 Mbps.
- Every level that would transcode this source states the cost in its second line, computed by the core:
  "Server converts to H.264 + AAC; HDR and object audio are lost".
- Setting **When the stream can't keep up**: Lower and tell me (default) / Ask first / Never lower.
- A step down shows a banner over the video that stays until dismissed ("Couldn't keep up at original. Now 1080p ·
  20 Mbps, converted by the server." with **Back to original**), turns the info chip amber with that reason, and the
  quality button reads "Auto · 1080p 20". A toast is not enough.
- A format the headset can't decode shows an error card naming it, with **Try again**, **Convert on server** (when
  possible) and **Close**. Never `finish()` silently, never fall back to a transcode on its own.
- The core reports the true `PlayMethod` (DirectPlay, DirectStream, Transcode).

## 6. AI 3D (cross-cutting)

The inference and rendering plan belongs to the AI 3D workstream; the UI draws this contract
(`ui/contracts/Ai3dUi.kt`):

```kotlin
data class Ai3dUi(val wanted: Boolean, val state: Ai3dState)
sealed interface Ai3dState {
    data object Available : Ai3dState                          // can start at once
    data class NeedsModel(val bytes: Long) : Ai3dState         // offer the download
    data class Preparing(val step: Ai3dStep, val fraction: Float?) : Ai3dState
    data class Ready(val source: Ai3dSource) : Ai3dState       // on device, analysis computer, precomputed
    data class Unavailable(val reason: Ai3dReason) : Ai3dState
}
enum class Ai3dStep { DownloadingModel, LoadingModel, EstimatingDepth, WaitingForAnalysisComputer }
enum class Ai3dReason { AlreadyStereo, ImmersiveProjection, HeadsetSoftware /* Horizon SDK < 207 */,
    NotYetForVideo, ConvertedStream /* needs the file's timestamps */, NoAnalysisComputer, TooSlow, Failed }
```

`Ai3dControl` is a two-segment **2D | AI 3D** control (**2D | 3D** for stereo sources), always present in the same
place:

| State | Look | Picture |
|---|---|---|
| Available | AI 3D selectable | 2D |
| NeedsModel | AI 3D with a download mark; selecting asks first ("about 100 MB, photos stay on the headset") | 2D |
| Preparing | spinner or ring on the segment, one line with the step | stays 2D and playable |
| Ready, wanted | AI 3D filled with the accent | 3D |
| Unavailable | segment disabled, **reason written beside it** (not only a tooltip), action when there is one | 2D |

The segment never claims 3D while the picture is 2D, and failure says so. Placement: the viewer's bottom bar, the
slideshow controls, the player's transport row, the detail page's **View** choice, the spatial player's controls,
and Settings › AI Features (defaults, model, analysis computer). Videos show the control from day one with
`NotYetForVideo` until inference lands.

## 7. Screens

Each screen is a stateless composable `XScreen(state, actions, modifier)` plus `XRoute` that connects it to the data
layer. Every one has loading, empty, error (with action) and, where relevant, signed-out and offline states.

### 7.1 Sign-in and server setup (`ui/signin`)
- Centred card, 420 dp: server, user name, password (`SecureFormField`), **Sign in** (primary, disabled until server
  and user are filled), **Receive from another device**, and **On This Device** when downloads exist.
- Errors under the form by code: can't reach server / wrong user or password / other (with the server's status).
- Stash: URL and API key (masked). **Test and save** saves only after a successful query. Distinct errors for a
  malformed URL, unreachable and refused.
- Device Setup: an opaque full page (QR, what to do on the other device), driven by a typed state
  (starting, waiting, received, failed).

### 7.2 Library Home (`ui/library/home`)
- Header: "Library"; **Browse & Search**, **Refresh**.
- Hero carousel: backdrop with scrim, title, facts, three lines of overview, **Play**/**Resume** and **Details**, page
  dots; advances every 8 s unless hovered. Height ≈ 0.4 × width, at most 360 dp, so a shelf shows below.
- Shelves: Continue Watching and Up Next as landscape cards with a resume bar that **play** on select (long-press:
  Details, Mark watched); Recently Added Movies and Shows as posters that open detail. Second line: series · S1 E2.
- Server unreachable: banner with **Retry** and the downloads shelf.

### 7.3 Browse and search (`ui/library/browse`)
Search field, segments All / Movies / Shows / Collections, sort dropdown, genre filter when present; paged poster
grid. Search results group into Movies, Shows and Episodes (landscape). No separate Episodes destination: episodes
live in their series.

### 7.4 Movie and episode detail (`ui/library/detail`)
```
[‹]  backdrop + scrim (220 dp), title, "2026 · 10 min · PG · ★ 7.4"
     badges: 4K · HDR10 · 3D · 5.1 · Object audio · HEVC
[▶ Resume 3:47] [Start over] [Download ▾state] [Watched] [Favorite]
Audio ▸ English 5.1   Subtitles ▸ Off   Quality ▸ Auto   View ▸ [2D | AI 3D]
Plays as: Direct Play · HEVC Main 10 · HDR10 shown as SDR · 5.1          [ⓘ]
overview
More Like This (shelf)   About (genre, released, runtime, rating)
```
Choices apply to this play; the defaults come from settings. Download shows queued, percent, downloaded (with delete)
or failed (with retry).

### 7.5 Series (`ui/library/detail`)
Backdrop, title, overview, **Play S1 E3** (next up), Favorite, Watched. Season selector (`SegmentedRow`; a
`Dropdown` above six). Episode rows: still, "3 · Title", runtime, two lines of overview, resume bar, watched and Up
Next badges; select plays, ⓘ opens the episode's detail. Opens scrolled to Up Next.

### 7.6 Pictures (`ui/pictures`)
Header: "Pictures", search, sort, layout toggle (Square / Original aspect), slideshow. Grid fills the page; Original
aspect is justified rows from each picture's dimensions. Long-press: Open, Slideshow from here, View in AI 3D. Not
configured: "Connect a Stash server" with the button. No results: "No pictures match …" with **Clear**. An applied
album shows a banner "Album: …" with ✕.

### 7.7 Albums (`ui/pictures`)
Search plus a grid of album cards (cover, name, count). Selecting one opens the Pictures grid filtered to it (same
grid, same paging, as on Apple); Back returns to Albums.

### 7.8 Photo viewer (`ui/viewer`)
The picture fills the window; chrome is overlaid, hides after 4 s and returns on tap.
```
[‹ Back]                  Title · 3 of 120                       [ⓘ]
                        picture (fit, pinch zoom, pan)
[2D | AI 3D  state]   [⏮] [▶ Slideshow] [⏭]                [Adjust] [⋯]
```
Adjust opens a side panel (brightness, contrast, saturation, Reset), closed on leaving; in 3D it is disabled with the
reason. ⓘ shows name, size, date and source. Thumbstick, swipe and arrow keys step through pictures.

### 7.9 Slideshow (`ui/viewer`)
The viewer with chrome hidden, crossfade between slides, screen kept on, Back stops. Controls on tap: previous,
pause, next, interval, **2D | AI 3D**. With AI 3D on, the next slide is prepared ahead; a slide not ready in time
shows in 2D and turns 3D when ready, with a small "Preparing 3D" mark, and never delays the show.

### 7.10 Video player, window (`ui/player`)
```
[‹ Library]  Title · S1 E2                 [✓ Direct Play · 1080p · HDR10→SDR · 5.1]
                               video, captions                      [Skip Intro]
3:47 ━━━━●━━┿━━━━━━━┿━━━━ 10:00
[⏮][↺10][⏯][10↻][⏭]   [Audio][Subtitles][Quality][2D | AI 3D][Speed][⋯]
```
- Overlaid; hides after 4 s of play, stays while paused or a panel is open. Transport 60 dp.
- **Audio**, **Subtitles**, **Quality**, **Speed** open the side panel. ⋯: Start over, Watched, chapters, subtitle size.
  A separate **Spatial** button (`Environment` icon) moves to the passthrough player.
- Skip Intro/Recap/Credits button from media segments; an Up Next card at the credits (countdown if autoplay is on).
- Preparing AI 3D: a small card over the video with the step. Quality banner and error card as in §5.3.
- Buffering shows a spinner; opening shows the title and "Opening".

### 7.11 Spatial player, immersive (`ui/player`)
Same composables as the window player on Spatial SDK panels: the video panel (grabbable, as now, 2.4 m wide), the
control panel below it (1.6 × 0.43 m, as now), pickers and info in a second panel to the right, captions on their own layer,
info chip on the video's top edge. Buttons: **Window** (back to the window player, same playhead), **Recenter**,
**Library**. Geometry and placement stay as they are.

### 7.12 Now Playing (`ui/nowplaying`)
Artwork, title, scrubber, ±10 s, play/pause, stop, the route line, **Show player**, **Move to Spatial**. Empty:
"Nothing is playing". Paired devices are a later section.

### 7.13 On This Device (`ui/ondevice`)
Grid of downloads with search, sort and type chips; per card queued, progress, ready, failed with **Retry**; delete
with confirmation; total space used. Works signed out and offline.

### 7.14 Settings (`ui/settings`)
A destination, not a sheet: section list beside the section when content is ≥ 640 dp wide, else pushed pages. **No row
without a working preference or action.**

| Section | Rows (backing) |
|---|---|
| Servers | Jellyfin: address, user, state, **Sign out** (confirm) or **Sign in**. Stash: address, state, **Test**, **Remove**. **Receive from another device** |
| Playback | Quality (`libraryQuality`); when the stream can't keep up; playback info; skip intro/credits (button or automatic); play next episode; hide controls automatically |
| Audio and subtitles | preferred audio language; preferred subtitle language (Off, forced only, a language; exists); subtitle size; Object audio (disabled with "not yet on this headset" until it exists) |
| AI features | AI 3D for photos; for slideshows; for videos (disabled with reason until inference); depth model (size, download, delete); analysis computer (pair, forget); Smooth Motion; AI HDR (disabled with reason on a non-HDR display) |
| Pictures and slideshows | grid layout; thumbnail titles; slideshow interval |
| Storage | downloads used, delete all; image cache size, **Clear**; depth model size |
| About | version, licences; Developer in debug builds |

## 8. What the player needs from playback code (not UI work)
Media3 track listing and selection; `AnalyticsListener` for the Playing facts; a `StateFlow` of the session (title,
ids, artwork, position, duration, playing, buffering, route, quality events, segments, chapters, errors) with
commands (play, pause, seek, speed, audio, subtitle, quality, view mode, stop). `PlaybackSession` stays the single
owner; presentations never reset the playhead.

## 9. What the screens need from `com.illixion.convolution.data`

A data workstream is building repositories and ViewModels. Its uncommitted draft on `quest-core` (2026-12-22, names
may change) already has `AuthState`, `LibraryState` (home, catalogs, search, series with seasons/episodes/next up,
collection), `PagedList`, `LibraryItem`, `PlaybackPlan`, `SubtitleTrack`, `DownloadEntry`, `ArtworkRequest`,
`StreamQuality`, `PlaybackPreferences` and `Notice`. The screens additionally need:

1. **Media facts**: an item detail call returning source video, audio and subtitle streams (§5.1 fields), for the
   badges, the pickers and "Plays as".
2. **Audio tracks** in `PlaybackPlan`; a plan request takes audio index, subtitle index, quality and view mode.
3. **Route and reasons**: predicted (detail) and actual (player) route, severity, reason codes, per-level cost text
   codes, the server's `TranscodingInfo`, quality-change events with from/to/reason, and the stall policy.
4. **Stable detail state**: `series` and `collection` are single slots in the draft. Opening a second series and going
   Back would show the wrong one; key them by id (or keep a stack).
5. **Stash**: pictures with id, title, **width and height**, date, thumbnail and full URLs; albums with cover and
   count; search, sort, album filter, paging; a test-connection call; typed errors.
6. **Settings repository**: flows for every preference in §7.14, persisted.
7. **Downloads**: progress flow, retry, delete, sizes; offline playback and browsing without a server.
8. **Segments and chapters** with the plan; resume/watched updates reflected in every list.
9. **Errors** as stable codes (the draft's `CoreException.code`); the UI owns the words.
10. **Now playing**: §8's session flow (from the data or playback layer, one of them).

Until a piece exists, the screen's `Route` adapts the current code or a fake and the `Screen` does not change.

## 10. Package and file structure

```
com/illixion/convolution/
  MainActivity.kt              theme + AppShell only                              Shell
  HomePlayerActivity.kt        the window player's activity                       E
  SpatialPlayerActivity.kt                                                        E
  data/                        data workstream; UI agents read only
  ui/theme/  ui/components/  ui/contracts/  ui/shell/                             Shell
  ui/library/home/  ui/library/browse/  ui/ondevice/  ui/nowplaying/              A
  ui/library/detail/                                                              B
  ui/pictures/                                                                    C
  ui/viewer/                                                                      D
  ui/player/                                                                      E
  ui/settings/  ui/signin/                                                        F
app/strings/{common,shell}.json (Shell), {library (A),detail (B),pictures (C),viewer (D),player (E),settings (F, sign-in too)}.json
app/src/test/java/com/illixion/convolution/ui/<area>/                             same owner as <area>
```

- Playback, renderer and analysis files (`PlaybackSession`, `SmoothMotionRenderer`, `Analysis*`, `DepthWarpPass`,
  `PhotoDepth`, `StereoPhoto`, core bridge) stay where they are and belong to the playback, format and AI 3D
  workstreams. UI agents call them through `ui/contracts`.
- `ui/contracts` holds only what more than one owner needs (navigation, `AppContext`, player and AI 3D types);
  a screen's own state and actions live in its owner's folder. Changes to contracts go through the Shell owner.
- After Phase 0, an agent edits only its own folders and string file. A needed shared-component change is a request
  to the Shell owner, not a local copy.
- Each agent works in its own `apple-worktree`.

### 10.1 What Phase 0 gives a screen owner

Each owner starts from an adapter that already hosts that screen's behaviour and replaces it in place. The entry
points are fixed (`ui/shell/Pages.kt` calls them; renaming one is a Shell change):

| Owner | Files today | Entry points |
|---|---|---|
| A | `library/home/LibraryHomeScreen`, `library/browse/BrowseScreen`, `ondevice/OnDeviceScreen`, `nowplaying/NowPlayingScreen` | `LibraryHomeRoute(app)`, `BrowseRoute(app, section)`, `OnDeviceRoute(app)`, `NowPlayingRoute(app)`, `MiniPlayer(app)` |
| B | `library/detail/{DetailScreen,SeriesScreen}` | `DetailRoute(app, itemId)`, `SeriesRoute`, `CollectionRoute` |
| C | `pictures/{PicturesScreen,PictureGrid,AlbumsScreen}` | `PicturesRoute`, `AlbumsRoute`, `AlbumPicturesRoute(app, albumId, title)` |
| D | `viewer/{ViewerScreen,ViewerImage}` | `ViewerRoute(app, page)` (`Page.Viewer` covers the window) |
| E | `player/{WindowPlayer,PlayerControls,Captions,PlaybackErrorCard}`, `HomePlayerActivity`, `SpatialPlayerActivity` | `WindowPlayer`, `PlayerControls`, `Captions(session)` |
| F | `settings/{SettingsScreen,StashSetupScreen,AnalysisSettingsSection}`, `signin/{SignInScreen,DeviceSetupScreen}` | `SettingsRoute`, `SettingsSectionRoute`, `StashSetupRoute`, `SignInRoute`, `DeviceSetupRoute` |

- **Contracts.** `AppContext` (`library`, `stash`, `navigation`, `playback: PlayerActions`, `play(item, PlayChoice)`);
  `Navigation` (`push(Page)`, `back()`, `select`, `popToRoot`; one back stack per destination, saved across restarts of
  the activity); `pageFor(item)`; `PlayerUiState`, `PlaybackInfoUi`, `TrackUi`, `QualityUi`; `Ai3dUi`.
- **Components.** `ScreenScaffold(title, onBack, tag, actions)`, `Shelf`, `MediaGrid(minCell, onNearEnd)`,
  `SectionHeader`; `PosterCard`, `LandscapeCard`, `AlbumCard`, `FormatBadge`, `BadgeRow`; `SegmentedRow`,
  `OptionRow`, `ConfirmDialog`, `ChoiceDialog`, `SettingSwitchRow`, `SettingChoiceRow`; `SearchField`, `FormField`,
  `SecureFormField`; `SidePanel(key, title, onClose)`; `Scrubber`, `Ai3dControl`, `PlaybackInfoChip`/`Panel`,
  `TrackPicker`, `QualityPicker`, `SpeedPicker`, `QualityBanner`, `MiniPlayerBar`; `EmptyState`, `ErrorState`,
  `ErrorRow`, `Banner`, `LoadingSkeleton`, `LoadMore`, `ProgressBar`, `Spinner`; `IconAction`, `Artwork`,
  `SignedImage`; wording helpers in `Words.kt`/`Media.kt`. See them all on Settings › **Component gallery** (debug builds).
- **Theme.** `ConvolutionTheme` wraps every activity and spatial window; `Layout` has gutter, card gap and target
  sizes; `CaptionColors`.
- **UI Set 1.0.0 gotchas.** `ColorScheme.surfaceColors()` and `BrushSpec.representativeColor` are internal (use
  `panelColors()` and `BrushSpec.flat`); surfaces are translucent, so anything over video or in its own window also
  needs `Modifier.opaqueBase(shape)`; `TextTileButton` is a tall square tile, not a list row (use `OptionRow`);
  icons are `metavrx.uiset.compose.theme.icons.Icons.Regular.*` with no sub-package import.
- **Strings.** `app/strings/<area>.json`; the generator requires the file's key prefix (`common_` or `app_name`,
  `shell_`, `library_`, `detail_`, `pictures_`, `viewer_`, `player_`, `settings_`/`signin_`) and rejects duplicate
  keys. Its tests: `python3 Quest/app/test_generate_string_resources.py`.
- **Known limits.** The Stash repository holds one picture query, so moving between Pictures and an album reloads.
  A title's home shelves come from the core, where Up Next includes resume items, so it can repeat Continue
  Watching. The simulator's `ui dump` omits spatial-window content, and it can't show a panel wider than its view.

## 11. Phases and acceptance

Build for every task: `./Quest/build-core.sh` (check the exit code) then
`./Quest/gradlew -p Quest :app:assembleDebug :app:testDebugUnitTest`. Simulator checks use Meta Spatial Simulator,
the disposable fixtures (`scripts/dev-stash.sh`, `scripts/dev-jellyfin.sh`; don't `reset` one another agent may be
using) and the DEBUG dev-launch sign-in (`Quest/README.md`). The `ui dump` omits spatial-window content in the
simulator: check panels by screenshot.

### Phase 0: shell and foundations (one agent, blocks the rest)
Strings generator reads `app/strings/*.json` and fails on duplicate keys; theme; components; contracts; rail,
destinations and back stacks; move today's screens into their new folders unchanged in behaviour; manifest sizes;
dark theme in both players. Done 2026-12-22 (simulator; screenshots in the shell worktree's
`build/quest-shell-shots/`, git-ignored).
- [x] One navigation bar (the rail) with icons; collapsed at 800 dp wide (checked at 800×500 and 1024×640; at
  1600×960 the rail stays expanded, but the simulator crops a panel that large, so it was not seen whole).
- [x] Back from any pushed page returns to its parent; Back at a root leaves the app.
- [x] No purple anywhere; player menu and captions are dark.
- [x] Every current function still works in the simulator; a component gallery screen (debug only) shows each
  shared component. The spatial player was not run (needs a headset).
- [x] Generator test for duplicate keys; unit tests for the navigator.

### Phase 1: screens (parallel, A–F)
| Owner | Scope | Simulator acceptance |
|---|---|---|
| A | Home, Browse, On This Device, Now Playing, mini player | fixtures' shelves with resume bars; search updates while typing; grid pages; leaving the player shows the mini player and Now Playing controls it; a download appears, progresses and plays with the server stopped |
| B | Detail, Series | the fixture series "Nebula Drift" shows its episodes by season and plays one; badges and audio list match the `DolbyElement4K_VisionAtmos` (when seeded) and DTS fixtures, with object audio marked as a source fact and no "Dolby"/"Atmos" in any label the app writes; Back returns to the previous shelf position |
| C | Pictures, Albums | square and original-aspect grids; album banner and Back; unconfigured, empty and unreachable states |
| D | Viewer, Slideshow | picture fills the window; chrome hides and returns; every `Ai3dState` renders from a debug switch with its text; slideshow advances with AI 3D mark |
| E | Window and spatial player | controls auto-hide; audio and subtitle switching keeps position; chip reads Direct Play on the fixtures and Server Transcode under a cap below the file's bitrate, with the loss stated; a step-down forced from a debug switch shows the persistent banner and **Back to original** works; a broken stream shows the error card |
| F | Settings, sign-in, Stash, Device Setup | every row changes behaviour and survives relaunch; password and API key masked; three distinct sign-in errors; Stash is saved only after a successful test; Device Setup opaque in all four languages |

### Phase 2: wiring and clean-up
Connect `Route`s to the data layer; connect format/object-audio and AI 3D work as they land; delete unused strings;
update `Quest/README.md`.
- [ ] A full pass of §2: every row fixed or written down as open.

### Only a headset can check
Immersive player layout and grab; anchored side panels' depth and comfort; stereo and AI 3D correctness and comfort;
hand-tracking accuracy on the targets; text size at viewing distance; theater view and resizing; Horizon's control
bar against the overlays; system keyboard; what the `AudioTrack` really outputs and how it sounds; decoder coverage
and performance; HDR handling; passthrough contrast.

## 12. Open choices for the user
1. **When the stream can't keep up**: default "lower and tell me" (as the Apple app lowers, plus a persistent banner
   and one-tap return) or "ask first" (strictest reading of accurate reproduction; playback waits for an answer).
2. **Navigation shape**: side rail in the window (specified: Meta's own component, works at every size) or a
   bottom spatial window imitating the visionOS ornament (closer to Apple, but competes with Horizon's control bar
   and needs an inline fallback).
3. **Scope**: Stash videos (a Videos destination) and Stash filter criteria are reserved, not specified. Add them to
   this redesign or leave them for later (assumed: later).

## 13. Verified toolkit reference

Checked with `javap` on the resolved artifacts (UI Set, Layout SDK 1.0.0 via BOM `com.meta.metavrx` 1.2026.0.0;
Media3 1.5.1) and Meta's docs. Don't use a name that isn't here without checking it the same way.

- UI Set `metavrx.uiset.compose`: `Surface`, `Text`, `Icon`; `button.Button/LabelButton/IconButton/ButtonShelf/
  TextTileButton`; `card.PrimaryCard/SecondaryCard/OutlinedCard`; `dialog.BasicDialog/IconDialog/InfoDialog/
  ChoiceListDialog`; `dropdown.Dropdown/IconDropdown` (items are a `PersistentList<DropdownItem>`);
  `navigation.SideNavItem`; `input.TextField/SearchBar`; `slider.Slider`; `control.Switch/Checkbox/RadioButton`;
  `tooltip.Tooltip`; `theme.UiSetTheme`, `darkColorScheme()`, `ColorScheme.withAccent`, `icons.Icons.Regular`.
  There is **no** top app bar, rail container, tab bar, segmented control, progress bar or password field.
- Layout SDK: `metavrx.layout.compose.SpatialScene`, `LocalSpatialSupported`;
  `metavrx.layout.window.compose.SpatialWindow`; `WindowModifier.size/anchor/offset`; `WindowAnchor.Start/End/Top/
  Bottom/Center`; `WindowFallback.Inline/Drop`. Docs mention `WindowModifier.background`, which 1.0.0 does not expose.
- Meta docs: [panels](https://developers.meta.com/vr/design/panels/),
  [layouts](https://developers.meta.com/vr/design/styles_layouts/),
  [hit targets](https://developers.meta.com/vr/design/styles_inputs_hit_targets/),
  [side navigation item](https://developers.meta.com/vr/documentation/android-apps/ui-navitem/),
  [anchors](https://developers.meta.com/horizon/documentation/android-apps/meta-vr-layout-anchors/),
  [spatial window best practices](https://developers.meta.com/horizon/documentation/android-apps/meta-vr-layout-best-practices/).
- Jellyfin field and parameter names (`VideoRangeType`, `AudioSpatialFormat`, `ChannelLayout`, `TranscodingInfo`,
  `audioStreamIndex`, `subtitleStreamIndex`, `subtitleMethod`) were checked against the fixture server's OpenAPI (12.2.0).
