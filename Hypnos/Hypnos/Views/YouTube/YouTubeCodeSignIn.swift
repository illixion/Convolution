/*
 Hypnos - the rows for signing in with a code (sideload builds only: `HYPNOS_YOUTUBE`)

 Rows of a `Form`/`List`; the work is `YouTubeTVSignIn`'s.
 */

#if HYPNOS_YOUTUBE

import CoreImage.CIFilterBuiltins
import SwiftUI

struct YouTubeCodeSignIn: View {
    @State private var model = YouTubeTVSignIn.shared

    static let footer = String(localized: "Plays what your account may watch, age-restricted videos included, without a web sign-in. Press Sign In With a Code, then on a phone open the address shown and enter the code. It doesn't add your home page or subscriptions.", comment: "YouTube sign-in with a code")

    var body: some View {
        Group {
            switch model.state {
            case .idle:
                if model.hasToken {
                    Label("Signed in with a code", systemImage: "checkmark.circle")
                    Button("Sign Out of Code Sign-In", role: .destructive) { Task { await model.signOut() } }
                } else {
                    Button("Sign In With a Code") { model.start() }
                }
            case .waiting(let userCode, let url, _):
                VStack(alignment: .leading, spacing: 12) {
                    Text("On a phone, open").foregroundStyle(.secondary)
                    Text(url.absoluteString).font(.headline)
                    Text("and enter").foregroundStyle(.secondary)
                    Text(userCode).font(.largeTitle.monospaced().bold())
                    if let image = Self.qr(url.absoluteString) {
                        image.interpolation(.none).resizable().frame(width: 160, height: 160)
                    }
                }
                Button("Cancel") { model.cancel() }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                Button("Try Again") { model.start() }
            }
        }
    }

    private static func qr(_ text: String) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}

#endif
