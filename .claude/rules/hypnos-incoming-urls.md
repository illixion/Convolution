---
paths:
  - "Hypnos/Hypnos/Views/IncomingURLHandler.swift"
  - "Hypnos/Hypnos/Delegates/SceneDelegate.swift"
  - "Hypnos/Hypnos/Info.plist"
  - "Hypnos/Hypnos/Services/StreamableURLResolver.swift"
  - "Hypnos/Hypnos/Services/DeviceSetup/**"
  - "Hypnos/Hypnos/Views/Settings/DeviceSetup*.swift"
---

# Hypnos: incoming URLs and Device Setup

Moved out of `CLAUDE.md`.

### Incoming URLs
The app registers a `hypnos://` custom URL scheme (declared in `Info.plist`, handled by **IncomingURLHandler**; a `SceneDelegate` notification path covers file-share cold launches that SwiftUI's `.onOpenURL` misses, so `AppModel.shouldProcessIncomingURL` de-dupes the double-fire). Hosts: `play?url=<link>` (also the default for a bare `hypnos://`), `image?id=<stashId>`, `scene`/`video`, and `setup` (settings carried from another device by `RAVEDeviceSetup`'s QR code).

**Device Setup** (Settings → Device Setup, `Services/DeviceSetup/`, `Views/Settings/DeviceSetup*.swift`) moves the servers and their sign-ins (`DeviceSetupPayload`: Stash key, Nextcloud app password, Jellyfin session) between two Convolutions, two ways, both RAVESDK's `RAVEDeviceSetup`. **By QR code:** the receiving device shows a code, the sender scans it and seals to its key over Bonjour (tvOS can only receive). **Through a file** (not tvOS): *Save a Setup File* seals the chosen servers under five EFF words that the sending screen shows once (`RAVESealedFile`, Apparition's scheme), and *Open a Setup File* asks for the words and applies the payload through the same `DeviceSetupPayload.apply`. The file route is for two apps on one device (Convolution and its copy hosted by Nexus have separate containers and keychains), AirDrop, or a folder; it is a `.json` file named `Convolution-Setup-<date>.json`, which a settings backup is not (a backup leaves secrets out by design).

- **StreamableURLResolver** classifies a `play` target as `.directVideo` (a file or an MP4/HLS-style stream, opened in a stream video window straight away) or `.notPlayable` (handed back to the image/file share path). **Web pages are not resolved.** The one exception is a YouTube link in a `HYPNOS_YOUTUBE` build, which `route` hands to `YouTubeResolver` before the page probe (see YouTube below).
- The old "Open in Spatial Viewer" Shortcut still points at `spatialstash://` and has to be recreated against `hypnos://`.
