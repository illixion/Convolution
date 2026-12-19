/*
 Hypnos - Apple TV: get a subtitle file the player doesn't have

 Presented over the player from the Subtitles menu's "Find Subtitles…". The search
 and the key set-up are the shared `SubtitleFinderContent` (Views/Subtitles). Beside
 it, a page served on the local network that a phone or Mac sends an SRT, WebVTT or
 ZIP to (address and QR code shown). Either hands a file to
 `SubtitleController.loadFile`, which shows it at once.
 */

#if os(tvOS)

import CoreImage.CIFilterBuiltins
import SwiftUI

struct TVSubtitleFinderView: View {
    let model: SubtitleFinderModel
    let season: Int?
    let episode: Int?
    /// Reads a file that arrived from a phone and shows it; returns an error message, or nil on success.
    let load: @MainActor (URL) async -> String?

    @State private var server = SubtitleUploadServer()

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            SubtitleFinderContent(model: model).frame(maxWidth: .infinity, alignment: .topLeading)
            phone.frame(width: 640, alignment: .top)
        }
        .padding(60)
        // Presented over the player: without a backing the page showed bare over whatever was behind it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .background(Color.black.opacity(0.6))
        .task {
            server.onFile = { data, name in receive(data, name: name) }
            server.start()
        }
        .onDisappear { server.stop() }
    }

    private var phone: some View {
        VStack(spacing: 20) {
            Text("Send From a Phone or Mac").font(.title2.bold())
            if let address = server.address {
                if let image = Self.qr(address) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 360, height: 360).padding(20).background(.white, in: .rect(cornerRadius: 20))
                }
                Text(address).font(.callout.monospaced()).multilineTextAlignment(.center)
                Text("Open it on a device on the same network and choose an SRT, WebVTT or ZIP file.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if let failure = server.failure {
                Text(failure).foregroundStyle(.orange)
            } else {
                ProgressView()
            }
        }
    }

    private func receive(_ data: Data, name: String) {
        Task {
            do {
                let url = try SubtitleDownloads.write(data, named: name, season: season, episode: episode)
                if let error = await load(url) { model.message = error } else { model.dismiss() }
            } catch {
                model.message = error.localizedDescription
            }
        }
    }

    private static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

#endif
