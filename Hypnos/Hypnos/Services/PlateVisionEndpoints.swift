#if os(visionOS)
import DebugTrace
import Foundation
import RAVEMedia

/// visionOS: switch AI 3D plates on, and fetch the fill model, without the Settings page.
@MainActor
enum PlateVisionEndpoints {
    static func register() {
        DebugSurface.shared.register([
            .command("aiPlates", "AI 3D photos as depth plates on or off (applies to the next picture opened in AI 3D).",
                     parameters: [.boolean("enabled", "plates on or off", required: true)]) { args in
                HypnosDefaults.store.set(args.bool("enabled") ?? false, forKey: PhotoWindowModel.aiPlatesVisionKey)
                return "plates \(PhotoWindowModel.usesAIPlates)"
            },
            .command("inpaintModel", "The learned fill model for AI 3D plates: action install|delete|status.",
                     parameters: [.string("action", "install|delete|status")]) { args in
                switch args.string("action") {
                case "install": try await RAVEInpaintModel.install(); return "installed"
                case "delete": RAVEInpaintModel.delete(); return "deleted"
                default: return "installed \(RAVEInpaintModel.isInstalled), compute \(RAVEInpaintModel.chooseCompute().rawValue), neuralEngineWarm \(RAVEInpaintModel.isNeuralEngineWarm)"
                }
            },
        ])
    }
}
#endif
