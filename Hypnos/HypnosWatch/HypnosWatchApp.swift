import SwiftUI

@main
struct HypnosWatchApp: App {
    @State private var model = HypnosWatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(model)
        }
    }
}
