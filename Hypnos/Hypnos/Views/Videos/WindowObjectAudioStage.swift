/*
 Hypnos - the sound stage of a film's object audio in its video window

 `VideoWindowModel+ObjectAudio` plays a film's objects through the film
 engine beside the window's own picture; this puts that engine's stage in
 the window, as the film player does: behind the picture with no depth of
 its own (`visionos-video-players.md`), the room in front of the window on
 visionOS, a virtual listener turned by the headphones on iOS and the Mac.
 The Cinema's own room takes over while it hosts the film's sound.
 */

import RAVEFilm
import SwiftUI

struct WindowObjectAudioStage: View {
    let windowModel: VideoWindowModel

    var body: some View {
        if windowModel.objectAudioActive {
            stage
        }
    }

    @ViewBuilder private var stage: some View {
        #if os(visionOS)
        let session = FilmSession.shared
        FilmStageView(player: session.player, listenerDistance: session.listenerPlacement,
                      onWindowScale: { session.windowScale = $0 })
            .frame(depth: 0)
            .allowsHitTesting(false)
        #elseif os(iOS) || os(macOS)
        FilmStageView(player: FilmSession.shared.player) { HeadphoneHeadTracker.shared.orientation }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
        #else
        EmptyView()
        #endif
    }
}
