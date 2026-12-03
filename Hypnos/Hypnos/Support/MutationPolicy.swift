/*
 Hypnos - what a device may change

 **Apple TV stays mostly read-only** (decided 2026-12-03). A TV has no lock
 screen, so whoever holds the remote could otherwise rewrite or delete the
 library. The line, in one place:

 - **Allowed everywhere, tvOS included:** ratings, Watched, Favorite (Library,
   Stash, music), playback progress reports, and the device's own settings,
   caches and saved filter views (local preferences, not library data).
 - **`allowsDestructiveChanges`, off on tvOS:** anything that deletes, or
   rewrites data that is shared or lives on a server: Stash edits, deletes and
   activity counters; Library metadata edits and Jellyfin playlist changes;
   installing or restarting anything on a server (Intro Skipper setup);
   deleting local or Photos files.
 - Handoff presence (`ServerHandoff`: what this device is playing, held 90 s
   in the server's memory) is not library data and is allowed on tvOS.

 It is checked twice: the UI hides or disables the control (so nobody sees a
 button that can't work), and the mutating entry points call `require()`
 themselves, so a menu that was missed, a debug endpoint or an incoming link
 still can't get through. Keep `#if os(tvOS)` for APIs that don't exist there;
 use this for *policy*.
 */

import Foundation

enum MutationPolicy {
    static var allowsDestructiveChanges: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    struct ReadOnlyDevice: LocalizedError {
        var errorDescription: String? {
            String(localized: "This device is read-only. Make this change on an iPhone, iPad, Mac or Apple Vision Pro.",
                   comment: "Shown when something that deletes or edits shared data is attempted on Apple TV")
        }
    }

    /// Throws on a device that mustn't make destructive changes.
    static func require() throws {
        guard allowsDestructiveChanges else { throw ReadOnlyDevice() }
    }
}
