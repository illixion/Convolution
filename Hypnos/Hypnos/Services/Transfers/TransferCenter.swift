/*
 Hypnos - Transfer center: what is downloading right now, in one place

 Three things move whole files onto the device, and all three ask first
 (`DownloadOffer`) and all three show up here while they run:

 - Library downloads for offline watching (`LibraryDownloads`'s queue; its
   jobs are listed through `rows` rather than copied, so there is one truth);
 - the video window's Share, which needs a real file for the share sheet;
 - YouTube downloads (sideload builds).

 The persistent UI (`ActiveTransfersPill`: an ornament-side capsule on
 visionOS, a bar over the content on iOS and macOS) reads `rows`. tvOS has
 no downloads and no sharing.
 */

import Foundation
import Observation

/// One line in the active-downloads list, whichever queue it came from.
struct TransferRow: Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case failed(String)
    }

    let id: String
    var title: String
    var detail: String?
    /// 0...1 when known.
    var fraction: Double?
    var state: State
    var cancel: @MainActor () -> Void
    var retry: (@MainActor () -> Void)?
}

@MainActor
@Observable
final class TransferCenter {
    static let shared = TransferCenter()

    /// A transfer started by the app itself (share, YouTube).
    struct Transfer: Identifiable {
        let id: String
        var title: String
        var detail: String?
        var fraction: Double?
        var failure: String?
    }

    private(set) var transfers: [Transfer] = []
    @ObservationIgnored private var cancellations: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var retries: [String: @MainActor () -> Void] = [:]

    private init() {}

    /// Adds a transfer to the list. `cancel` stops it and must not call back
    /// into `finish`; the center removes the row itself.
    func begin(id: String = UUID().uuidString, title: String, detail: String? = nil,
               retry: (@MainActor () -> Void)? = nil, cancel: @escaping @MainActor () -> Void) -> String {
        transfers.removeAll { $0.id == id }
        transfers.append(Transfer(id: id, title: title, detail: detail, fraction: nil))
        cancellations[id] = cancel
        retries[id] = retry
        return id
    }

    func update(_ id: String, fraction: Double?, detail: String? = nil) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].fraction = fraction
        if let detail { transfers[index].detail = detail }
    }

    func finish(_ id: String) {
        transfers.removeAll { $0.id == id }
        cancellations[id] = nil
        retries[id] = nil
    }

    func fail(_ id: String, message: String) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].failure = message
        transfers[index].fraction = nil
    }

    func cancel(_ id: String) {
        let action = cancellations[id]
        finish(id)
        action?()
    }

    func dismiss(_ id: String) { finish(id) }

    /// Every transfer in flight or failed and not yet dismissed: the app's
    /// own, and the Library's queue.
    var rows: [TransferRow] {
        var rows: [TransferRow] = []
        for job in LibraryDownloads.shared.orderedJobs {
            let title = job.item.episodeLabel.map { "\(job.item.seriesName ?? "") \($0) · \(job.item.title)" } ?? job.item.title
            let id = job.id
            switch job.phase {
            case .queued:
                rows.append(TransferRow(id: "library:\(id)", title: title, detail: nil, fraction: nil, state: .waiting,
                                        cancel: { LibraryDownloads.shared.cancel(itemId: id) }))
            case .preparing, .downloading:
                rows.append(TransferRow(id: "library:\(id)", title: title, detail: job.detail, fraction: job.fraction, state: .running,
                                        cancel: { LibraryDownloads.shared.cancel(itemId: id) }))
            case .failed(let message):
                rows.append(TransferRow(id: "library:\(id)", title: title, detail: nil, fraction: nil, state: .failed(message),
                                        cancel: { LibraryDownloads.shared.cancel(itemId: id) },
                                        retry: { LibraryDownloads.shared.retry(itemId: id) }))
            }
        }
        for transfer in transfers {
            let id = transfer.id
            rows.append(TransferRow(
                id: id, title: transfer.title, detail: transfer.detail, fraction: transfer.fraction,
                state: transfer.failure.map { .failed($0) } ?? .running,
                cancel: { TransferCenter.shared.cancel(id) },
                retry: retries[id]))
        }
        return rows
    }
}

#if DEBUG
extension TransferCenter {
    /// `-UITestDefault transferDemoOffer=1`: the consent sheet with canned choices; Download starts a demo transfer.
    static func demoOffer() -> DownloadOffer {
        DownloadOffer(
            title: "Demo Film (2026)",
            purpose: "to share it",
            startTitle: "Download and Share",
            note: "A demo of the sheet.",
            loadChoices: {
                [DownloadChoice(id: "original", title: "Original quality", detail: "4K", bytes: 4_200_000_000),
                 DownloadChoice(id: "mbps10", title: "1080p · 10 Mbps", detail: "Encoded by the server as you download", bytes: 1_100_000_000, isEstimate: true),
                 DownloadChoice(id: "mbps4", title: "720p · 4 Mbps", detail: "Encoded by the server as you download", bytes: 450_000_000, isEstimate: true)]
            },
            start: { choice in
                let id = TransferCenter.shared.begin(id: "demo-started", title: "Demo Film (2026)", detail: choice.id, cancel: {})
                TransferCenter.shared.update(id, fraction: 0.2)
            })
    }

    /// `-UITestDefault transferDemo=1`: two transfers that never finish, so a UI test can check the
    /// capsule, its list, Cancel and Try Again without a server.
    func startDemo() {
        guard transfers.isEmpty else { return }
        let a = begin(id: "demo-a", title: "Demo Film (2026)", detail: "Downloading to share", cancel: {})
        update(a, fraction: 0.4)
        let b = begin(id: "demo-b", title: "Demo Failure", detail: nil, retry: { TransferCenter.shared.finish("demo-b") }, cancel: {})
        fail(b, message: "Couldn't reach the server.")
    }
}
#endif
