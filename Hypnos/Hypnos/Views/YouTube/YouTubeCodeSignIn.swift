/*
 Hypnos - the rows for signing in with a code (sideload builds only: `HYPNOS_YOUTUBE`)

 Rows of a `Form`/`List`; the work is `YouTubeTVSignIn`'s.
 */

#if HYPNOS_YOUTUBE

import CoreImage.CIFilterBuiltins
import SwiftUI

struct YouTubeCodeSignIn: View {
    @State private var model = YouTubeTVSignIn.shared

    static let footer = String(localized: "Press Sign In With a Code, then on a phone open the address shown and enter the code. This is the Apple TV's only way to sign in; the other devices sign in with their own browser.", comment: "YouTube sign-in with a code")

    /// What this sign-in does and doesn't do, as measured 2026-12-24.
    static let limits = String(localized: "• Plays what your account may watch, age-restricted videos included.\n• Doesn't add your home page, subscriptions or history to the YouTube tab, and Up Next isn't personalised: YouTube's TV sign-in works only for playback.\n• Surround sound and normal playback don't use it, so they behave as before.\n• Signing out revokes it at Google.", comment: "YouTube sign-in with a code limits")

    var body: some View {
        Group {
            Label {
                Text(Self.limits).font(.footnote).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
            }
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
