---
paths:
  - "Hypnos/Hypnos/Model/LibrarySource.swift"
  - "Hypnos/Hypnos/Model/Tab.swift"
  - "Hypnos/Hypnos/Model/MainWindowModel.swift"
  - "Hypnos/Hypnos/Model/MediaContainer.swift"
  - "Hypnos/Hypnos/Protocols/*Source.swift"
  - "Hypnos/Hypnos/Services/*ImageSource.swift"
  - "Hypnos/Hypnos/Services/*VideoSource.swift"
  - "Hypnos/Hypnos/Services/LocalMediaSource.swift"
  - "Hypnos/Hypnos/Services/NextcloudMediaSource.swift"
  - "Hypnos/Hypnos/Services/PhotosIndex/**"
  - "Packages/NextcloudMedia/**"
  - "Hypnos/Hypnos/Services/Offline/**"
  - "Hypnos/Hypnos/Services/Playback/**"
  - "Hypnos/Hypnos/Services/Peers/**"
  - "Hypnos/Hypnos/Views/Playback/**"
  - "Hypnos/Hypnos/Views/Albums/**"
  - "Hypnos/Hypnos/Views/Filters/**"
  - "Hypnos/Hypnos/Views/TabBarOrnament.swift"
  - "Hypnos/Hypnos/Views/MainTabCatalog.swift"
  - "Hypnos/Hypnos/Views/ContentView.swift"
  - "Hypnos/Hypnos/Views/AppliedContainerBanner.swift"
  - "scripts/peer-remote-harness.py"
---

# Hypnos: library sources, tabs, Albums and browsing

Moved out of `CLAUDE.md`.

### Data Flow
Four library sources, chosen via `AppModel.librarySource` (`LibrarySource`: `.photos`/`.stash`/`.local`/`.nextcloud`) and resolved to the pair actually in force by `AppModel.effectiveLibrarySource`/`makeSources(for:apiClient:)`:
1. **PhotosImageSource/PhotosVideoSource** - The device photo library, via `PhotosIndexStore`. The default with no server configured, and always available — no setup needed.
2. **GraphQLImageSource/GraphQLVideoSource** - Fetches from a Stash server via `StashAPIClient`. Selectable once `stashServerURL` is set.
3. **LocalImageSource/LocalVideoSource** - Scans `Documents/Photos`/`Documents/Videos` for local files. Always available too, like Photos — needs no permission and no setup, so unlike Stash there's nothing to gate it behind. Settings → Local Files is informational only (where to put the files), not a toggle.
4. **Nextcloud** (`NextcloudMedia`, the in-repo package under `Packages/`) - A Nextcloud server's files under a chosen root folder, listed over WebDAV and signed in through Login Flow v2 so the app never sees the password. Selectable once `hasNextcloudServer`. Photos taken from a scan rather than an upload carry no server-side dimensions, which is what `MediaAspectStore` and the original-aspect grid's "Sources that report no dimensions" note below are about.

**Jellyfin is not a `LibrarySource`.** It feeds the separate **Library** tab and the film player through the server-agnostic `MediaServerLibrary` (`Services/Library/`), not the Pictures/Videos pipeline.

`AppModel.availableLibrarySources` is which of the four currently apply — Photos and Local unconditionally, Stash and Nextcloud once configured; `effectiveLibrarySource` falls back to Photos when the stored choice isn't one of them (server removed). The tab bar's library-switch button (`TabBarOrnament`, only shown on Pictures/Videos with more than one source available — which, with Local always in the list, means Pictures/Videos always) is a dropdown menu rather than a cycling button, since more than two sources made "tap to switch to the other one" ambiguous about where a tap would land.

Source protocols:
- `ImageSource` - Protocol for paginated image fetching with optional filter support
- `VideoSource` - Protocol for paginated video fetching

### Tab Navigation
Tabs defined in `Tab.swift`: Pictures, Videos, Albums, Library (Jellyfin), Now Playing, Filters, Windows (visionOS only), Settings. Tab switching managed by `ContentView` with ornament-based navigation via `TabBarOrnament`. The developer Console is a page under Settings → Developer (since 2026-12-15; the `.console` case stays for restored windows, never in the tab bar). **Now Playing** (`Views/Playback/NowPlayingHubView.swift`, every platform, tvOS too) lists what plays on this device (`LocalPlaybackRegistry`, which every video and film player feeds through `PlayerHandoff`'s transport, and the music session) and on each paired Convolution, with play/pause, ±10 s, a scrubber, Stop and Play on This Device; sending a title to a paired device (`PeerDeviceManager.transfer`: pause, send at the paused playhead, close the sender) switches the sender to it. `scripts/peer-remote-harness.py` checks handoff and remote control between a tvOS and an iOS simulator against the dev Jellyfin. **Filters is always there** and has two halves (a segmented switch, `filters.mode`): *Filters* (the Stash / Photos criteria for the grids; only offered while the library has something to filter by, `LibrarySource.offersFilters`) and **On This Device** (`Views/Filters/OfflineBrowserView.swift`): one grid of everything that opens without a network, from any source, with type chips (Pictures, Videos, Films & Shows, 3D Models), search and sort. In Local or Nextcloud, where there are no filters, the tab is only the on-device browser. `Services/Offline/OfflineCatalog.swift` builds the list: Documents/Photos and Documents/Videos files (the Library's `Videos/Jellyfin` downloads are Films & Shows, not Videos), Library downloads (`LibraryOfflineStore`), generated 3D models (`Gen3DLibrary`, sideload visionOS only) and **server pictures whose full size is in `DiskImageCache`**. The disk cache keeps only a hash of the URL, so a picture is *recorded* (`OfflineCatalog.notePicture`, from `PhotoWindowModel.loadDisplayImage`) when the viewer has its full size; pictures cached before 2026-11-19 are not listed until opened again, and a record whose file the cache evicted is dropped on the next reload. Opening an item goes through the same paths as the grids (photo / video windows, `LibraryPlayback`, the Gen3D volume). Not included: the Photos library (it is the device's own, with its own source) and music downloads (not wired yet).

Past a separator at the **end of the tab bar**, `TabBarOrnament` shows a **play button** that starts a slideshow of what the current tab is showing (Pictures/Videos with the filter in force). It's absent on other tabs, and on Pictures/Videos until content has loaded. This is the supported way to get "slideshow of what I'm looking at"; see `.claude/rules/hypnos-slideshows.md`. There used to be a Local tab with its own ornament-level slideshow case; Local is a library source now (see Data Flow above), and its folder browser (`LocalFolderBrowserView`, under Albums) offers its own per-folder "Play Slideshow" control in context instead.

### Albums Tab
`AlbumsTabView` browses whichever library is in force. For Photos and Stash, a container (`MediaContainer` — a Photos album/smart album, a Stash gallery, or for video a Stash group) is a single filter value: opening one calls `AppModel.applyContainer(_:isVideo:)`, which sets the matching field on `currentFilter`/`currentVideoFilter` and switches to Pictures/Videos, so there's no second content pipeline — paging, sort, and the rest of the filter are all the one the grids already use. `AppliedContainerBanner` is the way back, reading the applied filter rather than separate state so it can't disagree with the grid it's captioning.

Local doesn't fit that shape — a folder nests, and a `MediaContainer` is one filter value applied once, not a place to descend into and climb back out of — so `LocalFolderBrowserView` renders instead of the container grid whenever `appModel.effectiveLibrarySource == .local`: real up/down navigation over `Documents/Photos` or `Documents/Videos` (whichever `isVideo` — the same flag Photos/Stash use to split image vs. video containers — picks), with a folder tree state (`MainWindowModel.localFolderPath`, `.albumsReselected` for "pop to root" on a re-tap) that outlives tab switches for the same reason `albumsShowingVideos` does. Tapping a file opens it directly (no filter/apply step, since a folder's contents aren't a filter criterion); a per-folder "Play Slideshow" button covers what the ornament's slideshow button used to do for the old Local tab.
