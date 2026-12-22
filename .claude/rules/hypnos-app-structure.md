---
paths:
  - "Hypnos/Hypnos/HypnosApp.swift"
  - "Hypnos/Hypnos/HypnosScenes.swift"
  - "Hypnos/Hypnos/HypnosAppIntents.swift"
  - "Hypnos/Hypnos/Model/AppModel.swift"
  - "Hypnos/Hypnos/Views/Cinema/**"
  - "Hypnos/Hypnos/Views/Sleeve/**"
  - "Hypnos/Hypnos/Views/Pictures/PhotoSleeveRemote.swift"
---

# Hypnos: app structure (scenes, immersive spaces, forearm remote, AppModel)

Moved out of `CLAUDE.md`.

### App Structure
- **HypnosApp.swift** - App entry point defining scenes: main window, photo-detail pop-out, video-detail, shared-photo viewer (shared *videos* reuse video-detail), console, GPU memory monitor, remote-viewer (slideshows; the id predates the rename), and the immersive spaces: Spatial3DImmersiveSpace and the players' CinemaSpace (`Views/Cinema/`: big screen and head-locked sound for the film player and video windows), all `immersiveEnvironmentBehavior(.coexist)` so a system environment stays up. The wearer has a remote on the forearm in the immersive spaces: `Views/Sleeve/ForearmSleeve.swift` is the one driver (one hand-tracking ARKit session, `NSHandsTrackingUsageDescription`; the switch and arm in Sound and Picture's Cinema section; attach / detach to whichever space is open; a head-pose source), worn through RAVEEngine's `RAVESleeveWearer` (RAVEPanel, linked for visionOS only), and what's on the arm is a `SleeveRemote`: `Views/Cinema/CinemaRemote.swift` (`RAVESleevePresets.mediaRemote`, wired to whichever player owns the cinema, in the HUD and Big Screen, plus Recenter and Window) or `Views/Pictures/PhotoSleeveRemote.swift` (the photo viewer HUD, through RAVEUI's HUD space hooks). Debug: `sleeve`, `setSleeve`, `sleevePress`
- **HypnosAppIntents.swift** - App-target glue for `RAVEOpenMainWindowIntent` (RAVEUI): the `AppIntentsPackage` chain plus the Siri/Shortcuts phrases ("Open a Hypnos window"). Exists because a visionOS icon tap with any window alive summons the nearest window to the user (dragging pinned windows out of their rooms) with no public opt-out — the intent is the supported way to always get a fresh main window at your location. The window-session registry itself is RAVEUI's `RAVEWindowSessionRegistry` (the local `WindowSessionRegistry` was deleted). The type window values persist their size as is likewise RAVEUI's now, `RAVECodableSize` — same property names as the deleted local `CodableSize`, so existing scene-restoration archives still decode.
- **AppModel.swift** - Central `@Observable` state container for gallery data, server config, filter state, video playback state, memory monitoring, and persisted settings (UserDefaults)
