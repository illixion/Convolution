/*
 Hypnos - AI 3D at full resolution, per video

 AI 3D asks for and processes at most 1080p60 (Vergence's `AI3DLimits`): a
 Vision Pro drives no more (measured 2026-12-23), so bigger pictures are
 decoded smaller and servers are asked for their 1080p versions. 2D playback
 keeps the source's resolution. A viewer lifts the limit for one video, in the
 AI 3D menu, and it is remembered for that video only.

 Written only when the viewer flips it, never during playback: a write to
 `HypnosDefaults.store` updates every `@AppStorage` view.
 */

import Foundation

enum AI3DResolutionOverride {
    static let key = "ai3DFullResolutionVideos"
    /// The oldest are forgotten past this, so the list can't grow for ever.
    static let limit = 500

    static func isOn(_ identity: String, store: UserDefaults = HypnosDefaults.store) -> Bool {
        store.stringArray(forKey: key)?.contains(identity) == true
    }

    static func set(_ on: Bool, for identity: String, store: UserDefaults = HypnosDefaults.store) {
        var list = store.stringArray(forKey: key) ?? []
        list.removeAll { $0 == identity }
        if on { list.append(identity) }
        if list.count > limit { list.removeFirst(list.count - limit) }
        if list.isEmpty { store.removeObject(forKey: key) } else { store.set(list, forKey: key) }
    }
}
