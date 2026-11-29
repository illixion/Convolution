/*
 Hypnos - Managed Window Descriptors

 Describes each of the app's scenes to RAVEUI's window manager: what it is
 called in the Windows tab, and how to recreate it. The registry, the summon
 mechanics and the manager UI all live in `RAVEUI`; this file is only the app's
 half — its labels and its fresh-identity clones.

 Recreation is what makes Summon work. A summoned window is not recalled, it is
 recycled: its scene is destroyed and an equivalent one opened at the user (see
 RAVEWindowManager.swift for why a recall is the wrong move on visionOS 27).
 Cloning under a **new** window id is what lets the dismiss and the open be
 issued in the same turn without the fresh window matching the dying scene.
 */

import Foundation
import RAVEUI

#if os(visionOS)

// MARK: - Fresh-identity clones

extension PhotoWindowValue {
    /// Same image under a fresh window identity. `wasPushed` is dropped — a
    /// recreated window has no originating gallery window to pop back to, so it
    /// takes the standalone chrome (gallery button) instead.
    func recreated() -> PhotoWindowValue {
        var value = PhotoWindowValue(image: image, wasPushed: false)
        value.restoredSize = restoredSize
        return value
    }
}

extension VideoWindowValue {
    /// Same video and 3D state under a fresh window identity (see
    /// `PhotoWindowValue.recreated`).
    func recreated() -> VideoWindowValue {
        var value = VideoWindowValue(
            video: video,
            galleryVideos: galleryVideos,
            stereoscopicOverride: stereoscopicOverride,
            video3DSettings: video3DSettings,
            pseudo3DEnabled: pseudo3DEnabled,
            pseudo3DSettings: pseudo3DSettings,
            wasPushed: false
        )
        value.restoredSize = restoredSize
        return value
    }
}

extension RemoteViewerWindowValue {
    /// Same profile under a fresh window identity.
    func recreated() -> RemoteViewerWindowValue {
        var value = RemoteViewerWindowValue(configId: configId)
        value.restoredSize = restoredSize
        return value
    }
}

// MARK: - Descriptors

enum ManagedWindows {
    @MainActor
    static func main(_ windowId: UUID) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.main,
            windowId,
            label: RAVEWindowLabel(title: String(localized: "Gallery", comment: "Windows tab: the kind of window"), systemImage: "square.grid.2x2"),
            recreate: { _ in UUID() }
        )
    }

    @MainActor
    static func photo(_ value: PhotoWindowValue) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.photoDetail,
            value,
            label: RAVEWindowLabel(
                title: String(localized: "Photo", comment: "Windows tab: the kind of window"),
                subtitle: value.image.title ?? value.image.fileName
                    ?? value.image.fullSizeURL.lastPathComponent,
                systemImage: "photo"
            ),
            recreate: { $0.recreated() }
        )
    }

    @MainActor
    static func video(_ value: VideoWindowValue) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.videoDetail,
            value,
            label: RAVEWindowLabel(
                title: String(localized: "Video", comment: "Windows tab: the kind of window"),
                subtitle: value.video.title ?? value.video.streamURL.lastPathComponent,
                systemImage: "play.rectangle"
            ),
            recreate: { $0.recreated() }
        )
    }

    /// Shared media has no separable window identity — the item *is* the value
    /// the scene is keyed by — so this one reopens verbatim and waits for the
    /// old scene to disconnect first.
    @MainActor
    static func sharedPhoto(_ item: SharedMediaItem) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.sharedPhoto,
            item,
            label: RAVEWindowLabel(
                title: String(localized: "Shared Photo", comment: "Windows tab: the kind of window"),
                subtitle: item.originalFileName,
                systemImage: "square.and.arrow.down"
            )
        )
    }

    @MainActor
    static func remoteViewer(_ value: RemoteViewerWindowValue, appModel: AppModel) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.remoteViewer,
            value,
            label: RAVEWindowLabel(
                title: String(localized: "Slideshow", comment: "Windows tab: the kind of window"),
                subtitle: appModel.remoteViewerConfig(id: value.configId)?.name,
                systemImage: "play.square.stack"
            ),
            recreate: { $0.recreated() }
        )
    }

    @MainActor
    static func console() -> RAVEManagedWindow {
        .singleton(id: HypnosSceneID.console, label: RAVEWindowLabel(title: String(localized: "Console", comment: "Windows tab: the kind of window"), systemImage: "terminal"))
    }

    @MainActor
    static func gpuMemory() -> RAVEManagedWindow {
        .singleton(id: HypnosSceneID.gpuMemory, label: RAVEWindowLabel(title: String(localized: "GPU Memory", comment: "Windows tab: the kind of window"), systemImage: "memorychip"))
    }

    @MainActor
    static func video3DPanel() -> RAVEManagedWindow {
        .singleton(
            id: HypnosSceneID.video3DPanel,
            label: RAVEWindowLabel(title: String(localized: "3D Settings", comment: "Windows tab: the kind of window"), systemImage: "view.3d")
        )
    }

    @MainActor
    static func videoAdjustments() -> RAVEManagedWindow {
        .singleton(
            id: HypnosSceneID.videoAdjustments,
            label: RAVEWindowLabel(title: String(localized: "Adjustments", comment: "Windows tab: the kind of window"), systemImage: "slider.horizontal.3")
        )
    }

    #if HYPNOS_GEN3D
    @MainActor
    static func generatedModel(_ value: Gen3DWindowValue) -> RAVEManagedWindow {
        .value(
            id: HypnosSceneID.gen3d,
            value,
            label: RAVEWindowLabel(title: "Generated 3D", subtitle: value.image?.title, systemImage: "cube"),
            recreate: {
                Gen3DOpenWindows.closed($0)
                return $0.recreated()
            }
        )
    }

    @MainActor
    static func generatedModelLibrary() -> RAVEManagedWindow {
        .singleton(id: HypnosSceneID.gen3dLibrary, label: RAVEWindowLabel(title: "Generated 3D Library", systemImage: "cube"))
    }
    #endif
}

#endif
