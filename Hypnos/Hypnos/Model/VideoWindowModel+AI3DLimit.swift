/*
 Hypnos - Video Window: AI 3D's 1080p60 limit

 Which picture AI 3D plays. A server is asked for its 1080p version (Stash's
 transcode tier, Jellyfin's scaled stream, a YouTube rendition no bigger);
 anything played as it is (a local file, an MKV remuxed on the device) is
 decoded at 1080p by the stereo engine (`Pseudo3DStereoEngine.limitsAI3DPicture`).
 The viewer can lift it for one video (`AI3DResolutionOverride`).
 */

import DebugTrace
import Foundation
import RAVEMedia

extension VideoWindowModel {
    /// AI 3D holds this video to 1080p60.
    var ai3DLimited: Bool { !ai3DFullResolution }

    /// The source's own picture, as far as anything says: the server's, the
    /// renditions', or what 2D playback decoded. Nil when nothing has.
    var ai3DSourceSize: (width: Int, height: Int)? {
        if let width = librarySource?.width, let height = librarySource?.height { return (width, height) }
        if let width = video.sourceWidth, let height = video.sourceHeight { return (width, height) }
        #if HYPNOS_YOUTUBE
        if youTubeID != nil, let top = youTubeRenditions.first?.height { return (top * 16 / 9, top) }
        #endif
        if let size = flatPictureSize { return (Int(size.width), Int(size.height)) }
        return nil
    }

    /// The source's picture is bigger than the limit: what asking a server
    /// for a smaller one is about.
    var ai3DPictureExceedsLimit: Bool {
        ai3DSourceSize.map { AI3DLimits.exceeds(width: $0.width, height: $0.height) } ?? false
    }

    /// The source is over the limit in size or frame rate.
    var ai3DSourceExceedsLimit: Bool {
        ai3DPictureExceedsLimit || (pictureFrameRate ?? 0) > AI3DLimits.maximumFrameRate + 1
    }

    /// Whether the Full Resolution switch would change anything: over the limit,
    /// or nothing has said how big the picture is.
    var offersAI3DFullResolution: Bool {
        ai3DFullResolution || ai3DSourceSize == nil || ai3DSourceExceedsLimit
    }

    /// Lifts or restores the limit for this video, and remembers it.
    func setAI3DFullResolution(_ on: Bool) {
        guard on != ai3DFullResolution else { return }
        ai3DFullResolution = on
        AI3DResolutionOverride.set(on, for: video.identity)
        AppLogger.videoWindow.info("AI 3D full resolution \(on ? "on" : "off", privacy: .public)")
        dismissQualityNotice()
        stereoLoadAdvisedIdentity = nil
        applyAI3DStreamChoice()
    }

    /// Stash's 1080p tier, when AI 3D should play it.
    var wantsAI3DStashTier: Bool {
        ai3DLimited && video.ai3DStreamURL != nil && !usingTranscodedStream
            && video.sourceHeight != nil && ai3DPictureExceedsLimit
    }

    /// Swaps the stream to the one AI 3D should play, or back. Does nothing
    /// outside AI 3D, or when the stream playing is already the right one.
    func applyAI3DStreamChoice() {
        guard shouldUsePseudo3D else { return }
        #if HYPNOS_YOUTUBE
        applyYouTubeAI3DLimit()
        #endif
        if wantsAI3DStashTier != ai3DUsesStashTier, video.ai3DStreamURL != nil {
            carryPositionToNextRenderer(reason: "AI 3D resolution")
            streamSwitchStart = currentTime
            ai3DUsesStashTier = wantsAI3DStashTier
            resolvePlaybackRenderer()
        }
        applyAI3DLibraryPicture()
    }

    /// A Library title over the limit: the server's stream scaled to 1080p
    /// while AI 3D plays, the viewer's level otherwise.
    func applyAI3DLibraryPicture() {
        guard offersQualityChoice else { return }
        let wanted = shouldUsePseudo3D && ai3DLimited && ai3DPictureExceedsLimit
        guard wanted != ai3DAutoCappedLibrary else { return }
        ai3DAutoCappedLibrary = wanted
        switchStream(to: preferredStreamLevel, reason: wanted ? "AI 3D" : "leaving AI 3D's size", forAI3D: wanted)
    }

    /// The level the viewer's own Quality choice asks for (nil: the original).
    var preferredStreamLevel: LibraryStreamQuality? {
        streamLevel ?? (qualityPreference.videoBitrate == nil ? nil : qualityPreference)
    }
}
