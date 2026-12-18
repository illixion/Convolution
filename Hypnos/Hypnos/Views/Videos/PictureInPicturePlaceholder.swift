/*
 Hypnos - what the video window shows while its picture floats in Picture in Picture

 The system moves the picture into its own floating window; leaving the same frames playing in the
 window too showed the video twice. This covers the window's picture with a reminder and a way back
 (iOS and macOS; visionOS and tvOS have no system Picture in Picture for this player).
 */

import SwiftUI

struct PictureInPicturePlaceholder: View {
    /// Brings the picture back into the window.
    let exit: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.black)
            VStack(spacing: 14) {
                Image(systemName: "pip")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Playing in Picture in Picture")
                    .font(.headline)
                    .foregroundStyle(.white)
                Button("Return to Window", action: exit)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("player.pictureInPicture.return")
            }
        }
        .accessibilityElement(children: .contain)
    }
}
