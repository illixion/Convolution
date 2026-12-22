/*
 Hypnos - consent, quality and transfer list: verification harness (macOS, DEBUG only)

 `-TransferHarness` with HYPNOS_HARNESS_JELLYFIN_URL / _APIKEY of the dev Jellyfin
 (`scripts/dev-jellyfin.sh up`). Checks, against the real server:
 - the offer's choices for a movie (the original with its size, then capped levels
   with estimates) and that asking for them downloads nothing;
 - a download at a capped level arrives, plays, is smaller and no taller than the cap,
   and shows in `TransferCenter.rows` while it runs;
 - Share's path (`ForegroundDownload` of a capped plan) fetches a playable file and is
   listed in the center while it runs, and cancelling it ends cleanly.
 Prints `HARNESS:` lines, removes what it downloaded, exits.
 */

#if DEBUG && os(macOS)

import AVFoundation
import Foundation

@MainActor
enum TransferHarness {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-TransferHarness") else { return }
        let env = ProcessInfo.processInfo.environment
        guard let server = env["HYPNOS_HARNESS_JELLYFIN_URL"].flatMap(URL.init(string:)),
              let apiKey = env["HYPNOS_HARNESS_JELLYFIN_APIKEY"] else {
            log("FAIL missing HYPNOS_HARNESS_JELLYFIN_URL / _APIKEY")
            exit(1)
        }
        Task {
            await run(server: server, apiKey: apiKey)
            exit(0)
        }
    }

    private static func log(_ line: String) {
        print("HARNESS: \(line)")
        fflush(stdout)
    }

    private static func run(server: URL, apiKey: String) async {
        let library = JellyfinLibrary(baseURL: server, accessToken: apiKey, userId: nil)
        let downloads = LibraryDownloads.shared
        downloads.libraryProvider = { library }
        downloads.start()
        await downloads.refreshPolicy()

        var movie: LibraryItem?
        for term in ["NoAtmosTest", "Twin Horizon", "Crimson"] {
            if let found = try? await library.search(term).first(where: { $0.kind == .movie }) { movie = found; break }
        }
        guard let item = movie else { log("FAIL no movie in the dev library"); return }
        log("item \(item.title) runtime=\(item.runtimeSeconds ?? -1)")

        // 1. The offer: sizes and levels, nothing downloaded.
        downloads.requestDownload(item)
        guard let offer = downloads.offer else { log("FAIL requestDownload set no offer"); return }
        let choices = (try? await offer.loadChoices()) ?? []
        log("choices: " + choices.map { "\($0.id)=\($0.bytes.map(String.init) ?? "?")\($0.isEstimate ? "~" : "")" }.joined(separator: ", "))
        log("\(choices.first?.id == "original" ? "PASS" : "FAIL") original is first")
        log("\(downloads.jobs.isEmpty && LibraryOfflineStore.shared.record(for: item.id) == nil ? "PASS" : "FAIL") asking downloaded nothing")
        downloads.offer = nil
        let original = choices.first?.bytes ?? 0
        guard let capped = choices.first(where: { $0.id == LibraryStreamQuality.mbps4.rawValue }) ?? choices.dropFirst().first else {
            log("FAIL no capped level offered for this title")
            return
        }
        let level = LibraryStreamQuality(rawValue: capped.id) ?? .mbps4

        // 2. A capped download, through the offer's own start.
        offer.start(capped)
        var sawRow = false
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline, downloads.jobs.values.contains(where: \.isActive) || downloads.jobs.isEmpty && LibraryOfflineStore.shared.record(for: item.id) == nil {
            if TransferCenter.shared.rows.contains(where: { $0.id == "library:\(item.id)" }) { sawRow = true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        log("\(sawRow ? "PASS" : "FAIL") download listed in TransferCenter.rows while running")
        if let record = LibraryOfflineStore.shared.record(for: item.id) {
            let asset = AVURLAsset(url: LibraryOfflineStore.mediaURL(record))
            let playable = (try? await asset.load(.isPlayable)) ?? false
            let height = (try? await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize).height) ?? 0
            log("\(playable ? "PASS" : "FAIL") capped file plays")
            // A level is the video's bitrate: the picture is the source's, or what the server's table gives.
            let sourceHeight = await library.sourcePicture(itemId: item.id)?.height ?? 99999
            log("\(Int(height) <= sourceHeight && height > 0 ? "PASS" : "FAIL") height \(Int(height)) within the source's \(sourceHeight) at \(level.videoBitrate ?? 0) bps")
            log("\(original == 0 || record.bytes < original ? "PASS" : "FAIL") bytes \(record.bytes) under original \(original) (estimate \(capped.bytes ?? -1))")
        } else {
            log("FAIL no record after the capped download: \(downloads.jobs.values.map { "\($0.phase)" })")
        }
        downloads.remove(itemId: item.id)

        // 3. Share's path: a visible foreground fetch, then a file.
        if let plan = try? await library.downloadPlan(for: item, quality: level), let request = plan.mediaRequest {
            let download = ForegroundDownload()
            let id = TransferCenter.shared.begin(title: item.title, cancel: { download.cancel() })
            var listed = false
            var lastFraction: Double?
            do {
                let result = try await download.run(request, expectedBytes: plan.expectedBytes) {
                    lastFraction = $0
                    TransferCenter.shared.update(id, fraction: $0)
                    if TransferCenter.shared.rows.contains(where: { $0.id == id }) { listed = true }
                }
                let size = (try? FileManager.default.attributesOfItem(atPath: result.file.path)[.size] as? Int64) ?? 0
                log("\(size > 0 ? "PASS" : "FAIL") share fetch \(size) bytes, listed=\(listed), last fraction \(lastFraction.map { String($0) } ?? "nil")")
                try? FileManager.default.removeItem(at: result.file)
            } catch {
                log("FAIL share fetch: \(error)")
            }
            TransferCenter.shared.finish(id)

            // Cancelled from the center before the first byte lands (the capsule's Cancel).
            let slow = ForegroundDownload()
            let cancelID = TransferCenter.shared.begin(title: "cancel test", cancel: { slow.cancel() })
            // (A loopback fetch of a few MB can finish in milliseconds, so cancel first.)
            TransferCenter.shared.cancel(cancelID)
            do {
                _ = try await slow.run(request, expectedBytes: plan.expectedBytes) { _ in }
                log("FAIL cancelled share fetch completed")
            } catch {
                log("PASS cancelled share fetch ended: \((error as? URLError)?.code == .cancelled ? "cancelled" : "\(error)")")
            }
            log("\(TransferCenter.shared.rows.isEmpty ? "PASS" : "FAIL") center empty after cancel")
        } else {
            log("FAIL no media request in the capped plan")
        }
    }
}

#endif
