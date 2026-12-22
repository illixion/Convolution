---
paths:
  - "Hypnos/Hypnos/Views/WindowsTabView.swift"
  - "Hypnos/Hypnos/Model/ManagedWindows.swift"
  - "Hypnos/Hypnos/Model/*WindowValue.swift"
  - "Hypnos/Hypnos/Model/SharedMediaItem.swift"
  - "Hypnos/Hypnos/Views/ContentView.swift"
  - "Hypnos/Hypnos/HypnosApp.swift"
---

# Hypnos: Windows tab (window manager)

Moved out of `CLAUDE.md`.

### Windows Tab (window manager)
`WindowsTabView` is the app's window inventory: every open window with **Summon** and **Close** on each, plus Hide All / Close All underneath. The registry, the rows and the recycle mechanics are **RAVEUI's** `RAVEWindowRegistry` / `RAVEWindowManagerView`; the app supplies only labels and fresh-identity clones, in `Model/ManagedWindows.swift`, applied to each scene root in `HypnosApp` via `.manageWindow(...)`.

**Summon is a recycle, not a recall** — it dismisses the scene and opens an equivalent fresh one. That serves the ordinary case (fetch a window snapped in another room) *and* the visionOS 27 regression where a summoned scene is activated but never re-attached to a compositor placement, leaving the window permanently invisible while the scene still reports itself active and visible (`internal_docs/visionos27-invisible-window-feedback.md`; reproduces with stock Clock). Nothing app-side redraws such a scene, so destroying it is the only recovery — and `openWindow` against the live scene is the call that *causes* it, which is why the same dismiss-then-reopen shape already guards the cross-room summon in `ContentView.handleRemoteViewerOpenIfNeeded` / `handlePhotoWindowOpenIfNeeded`.

The `recreated()` clones on `PhotoWindowValue` / `VideoWindowValue` / `RemoteViewerWindowValue` / `RemoteAlertWindowValue` carry the same content under a **new window id**, which is what lets the dismiss and the open be issued in the same turn without the fresh window matching the dying scene. `SharedMediaItem` has no separable identity, so its window reopens verbatim after waiting for teardown. Recreated windows drop `wasPushed` — there is no originating gallery window left to pop back to.

Main windows are managed too, so a second Gallery window parked in another room is recoverable; each Windows tab excludes the window it is displayed in (RAVEUI's `raveWindowToken` environment value). Close All goes underneath SwiftUI to UIKit scene sessions (`RAVEWindowScenes.destroyAll(except:)`) because a window that never got a layout pass never registered — which is exactly the launch-time variant of the same bug.
