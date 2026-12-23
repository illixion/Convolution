/*
 Hypnos - Covering 3D thumbnails

 On visionOS the Depth and Diorama thumbnails stand out of the window, so they
 draw over a sheet or alert presented above the grid. Whoever presents one marks
 the content under it, and the cells show their flat picture meanwhile.
 */

import RAVESupport
import SwiftUI

extension EnvironmentValues {
    /// Something is presented over this content.
    @Entry var tilesCovered = false
}

extension View {
    /// Flattens the 3D thumbnails below while `covered`. Apply to the presenting content.
    func coversTiles(_ covered: Bool) -> some View {
        transformEnvironment(\.tilesCovered) { $0 = $0 || covered }
    }

    /// RAVE's welcome and reminder cards, with the thumbnails flat under them.
    func supportWelcomeOverTiles(_ config: RAVESupportConfig) -> some View {
        modifier(SupportWelcomeOverTiles(config: config))
    }
}

private struct SupportWelcomeOverTiles: ViewModifier {
    let config: RAVESupportConfig
    @State private var presented = false

    func body(content: Content) -> some View {
        content
            .coversTiles(presented)
            .raveSupportWelcome(config) { presented = $0 }
    }
}
