import DebugTrace
import Foundation
import RAVEMedia

/// Analysis tracks for Smooth Motion on a 3D title: the fields `vergence
/// analyze` computed ahead, which let the 3D picture get in-between frames
/// for both eyes from one motion field (Vergence's `SharedFieldInterpolator`;
/// `docs/plans/blu-ray-3d-smooth-motion.md`).
///
/// Three places, in order:
/// - A file in Documents/Smooth Motion (the Files app shows it under the
///   app), named after the film as the Library shows it, or after its
///   Jellyfin item id: `Bumblebee.vgat`. Indexed whole, from a mapped file.
/// - The Jellyfin server, whose Convolution plugin analyses every 3D title
///   once (`SmoothMotionService`, a nightly task on a Mac server) and serves
///   the track in chunks, read around the playhead as the film plays
///   (Vergence's `StreamingAnalysisTrack`), once it is whole.
/// - An analysis coordinator (`AnalysisCoordinator`, `vergenced`), when one
///   is set: told where the film is playing, it has workers make the pieces
///   around the playhead first and serves chunks while they fill.
enum SmoothMotionTracks {
    static var folder: URL {
        URL.documentsDirectory.appending(path: "Smooth Motion", directoryHint: .isDirectory)
    }

    /// The fields for the 3D title `source` (with Jellyfin local/plugin fallbacks
    /// when `source` is Jellyfin), or nil when there is no track for it.
    /// - Parameter startSeconds: where playback starts, so the server's
    ///   first chunks are fetched before the player asks.
    static func fields(name: String, id: String, startSeconds: Double = 0) async -> AnalysisTrackFieldProvider? {
        await fields(source: .jellyfin(id: id), name: name, startSeconds: startSeconds)
    }

    static func fields(source: AnalysisSource, name: String = "", startSeconds: Double = 0,
                       payload: AnalysisCoordinator.Payload? = nil) async -> AnalysisTrackFieldProvider? {
        if case .jellyfin(let id) = source {
            if let local = await localFields(name: name, id: id) { return local }
            if let library = await MainActor.run(body: { LibraryService.current() }),
               let server = await serverFields(library: library, id: id, startSeconds: startSeconds) {
                return server
            }
        }
        guard let coordinator = await AnalysisCoordinator.resolve() else { return nil }
        return await coordinatorFields(coordinator, source: source, startSeconds: startSeconds, payload: payload)
    }

    /// A Blu-ray worker makes only the pieces around the current playlist
    /// position. The film's display clock includes the first clip's IN time.
    static func liveMVCFields(id: String, filmTime: Double, origin: Double,
                              payload: AnalysisCoordinator.Payload) async -> AnalysisTrackFieldProvider? {
        guard let coordinator = await AnalysisCoordinator.resolve(), !Task.isCancelled else { return nil }
        return await coordinatorFields(coordinator, source: .jellyfin(id: id),
                                       startSeconds: max(0, filmTime - origin),
                                       timeOffset: -origin, payload: payload)
    }

    /// The fields for a 2D title (flat, or played as AI 3D): only an
    /// analysis coordinator makes them (`smooth-motion-2d`, the whole
    /// picture's flow), while it plays. Nil without a coordinator, or for a
    /// title it won't take (a 3D one). Pairs the track doesn't cover yet get
    /// the device's own interpolator.
    static func monoFields(id: String, startSeconds: Double = 0) async -> AnalysisTrackFieldProvider? {
        await monoFields(source: .jellyfin(id: id), startSeconds: startSeconds)
    }

    static func monoFields(source: AnalysisSource, startSeconds: Double = 0,
                           payload: AnalysisCoordinator.Payload? = nil) async -> AnalysisTrackFieldProvider? {
        guard let coordinator = await AnalysisCoordinator.resolve() else { return nil }
        return await coordinatorFields(coordinator, source: source, startSeconds: startSeconds,
                                       workload: AnalysisCoordinator.smoothMotion2D, payload: payload)
    }

    /// AI 3D's depth for a 2D title from an analysis coordinator
    /// (`ai-3d-depth`: the offline pipeline with a larger model), read as it
    /// fills; the player warps it and runs its own model only for frames it
    /// doesn't hold yet. Nil without a coordinator, or for a 3D title.
    static func depthTrack(source: AnalysisSource, startSeconds: Double = 0,
                           payload: AnalysisCoordinator.Payload? = nil) async -> AnalysisDepthTrack? {
        guard let coordinator = await AnalysisCoordinator.resolve(),
              let (track, status) = await coordinatorTrack(coordinator, source: source, startSeconds: startSeconds,
                                                           workload: AnalysisCoordinator.aiDepth,
                                                           payload: payload) else { return nil }
        return AnalysisDepthTrack(lookup: track, frameRate: status.frameRate)
    }

    /// AI HDR's gain grids for an SDR title from an analysis
    /// coordinator (`ai-hdr`), read as they fill. Nil without a coordinator
    /// or for a title it won't take (a 3D one).
    static func gainGrids(source: AnalysisSource, startSeconds: Double = 0,
                          payload: AnalysisCoordinator.Payload? = nil) async -> GainGridPlayback? {
        guard let coordinator = await AnalysisCoordinator.resolve(),
              let (track, status) = await coordinatorTrack(coordinator, source: source, startSeconds: startSeconds,
                                                           workload: AnalysisCoordinator.aiHDR,
                                                           payload: payload) else { return nil }
        return GainGridPlayback(lookup: track, frameRate: status.frameRate, inflate: AnalysisDeflate.inflate)
    }

    private static func coordinatorFields(_ coordinator: AnalysisCoordinator, source: AnalysisSource, startSeconds: Double,
                                          workload: String = AnalysisCoordinator.smoothMotion3D,
                                          timeOffset: Double = 0,
                                          payload: AnalysisCoordinator.Payload? = nil) async -> AnalysisTrackFieldProvider? {
        guard let (track, status) = await coordinatorTrack(coordinator, source: source, startSeconds: startSeconds,
                                                           workload: workload, payload: payload) else { return nil }
        return AnalysisTrackFieldProvider(lookup: track, frameRate: status.frameRate, timeOffset: timeOffset,
                                          needsDisparity: workload == AnalysisCoordinator.smoothMotion3D,
                                          inflate: AnalysisDeflate.inflate)
    }

    /// A title's track for `workload`, read from the coordinator in chunks
    /// around the playhead, which it is told as the track is read.
    private static func coordinatorTrack(_ coordinator: AnalysisCoordinator, source: AnalysisSource, startSeconds: Double,
                                         workload: String,
                                         payload: AnalysisCoordinator.Payload? = nil) async -> (StreamingAnalysisTrack, AnalysisCoordinator.Status)? {
        let scopedReporter = payload?.playbackSession.map { _ in
            AnalysisPlayheadReporter(coordinator: coordinator, source: source, workload: workload,
                                     startSeconds: startSeconds, payload: payload)
        }
        let status: AnalysisCoordinator.Status
        do {
            status = try await coordinator.playing(source: source, seconds: startSeconds, workload: workload,
                                                   handOver: true, payload: payload)
        } catch {
            // Not a title it works on (2D for 3D work and the reverse, a disc), or the server is away.
            AppLogger.filmPlayer.info("Analysis server: no \(workload, privacy: .public) track for \(source.server, privacy: .public) (\(error.logCode, privacy: .public))")
            return nil
        }
        guard !Task.isCancelled, status.chunks > 0, status.chunkSeconds > 0 else { return nil }
        let reporter = scopedReporter ?? AnalysisPlayheadReporter(coordinator: coordinator, source: source, workload: workload,
                                                startSeconds: startSeconds, payload: payload)
        let track = StreamingAnalysisTrack(chunkSeconds: status.chunkSeconds, chunkCount: status.chunks,
                                           retrySeconds: 1.5, partialRefetchSeconds: 1.5,
                                           label: workload,
                                           onDemand: { reporter.note($0) }) { index in
            try await coordinator.chunk(source: source, index: index, workload: workload)
        }
        track.prefetch(at: startSeconds)
        AppLogger.filmPlayer.info(
            "Analysis server track (\(source.server, privacy: .public)/\(workload, privacy: .public)) \(status.state, privacy: .public), \(status.piecesDone, privacy: .public) of \(status.pieces, privacy: .public) pieces, \(status.chunks, privacy: .public) chunks")
        return (track, status)
    }

    private static func localFields(name: String, id: String) async -> AnalysisTrackFieldProvider? {
        await Task.detached(priority: .utility) {
            for base in [id, name] {
                let file = folder.appending(path: fileName(base) + ".vgat")
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let started = Date()
                do {
                    let index = try AnalysisTrackIndex(Data(contentsOf: file, options: .alwaysMapped))
                    AppLogger.filmPlayer.info(
                        "Smooth Motion track \(file.lastPathComponent, privacy: .private(mask: .hash)): \(index.entries.count, privacy: .public) records, indexed in \(Date().timeIntervalSince(started) * 1000, format: .fixed(precision: 0), privacy: .public) ms")
                    return AnalysisTrackFieldProvider(index: index, inflate: AnalysisDeflate.inflate)
                } catch {
                    AppLogger.filmPlayer.error(
                        "Smooth Motion track \(file.lastPathComponent, privacy: .private(mask: .hash)) unreadable: \(error.logCode, privacy: .public)")
                }
            }
            return nil
        }.value
    }

    private static func serverFields(library: JellyfinLibrary, id: String, startSeconds: Double) async -> AnalysisTrackFieldProvider? {
        let status: JellyfinLibrary.SmoothMotionServerTrack
        do {
            status = try await library.smoothMotionTrack(itemId: id)
        } catch {
            // An older plugin has no such route (404), or the server is away.
            AppLogger.filmPlayer.info("Smooth Motion: no server track (\(error.logCode, privacy: .public))")
            return nil
        }
        guard status.state == "ready", let chunkSeconds = status.chunkSeconds, chunkSeconds > 0,
              let chunks = status.chunks, chunks > 0 else {
            let progress = status.progress.map { String(format: " %.0f%%", $0 * 100) } ?? ""
            AppLogger.filmPlayer.info(
                "Smooth Motion: server track \(status.state, privacy: .public)\(progress, privacy: .public)\(status.reason.map { ": " + $0 } ?? "", privacy: .public)")
            return nil
        }
        let track = StreamingAnalysisTrack(chunkSeconds: chunkSeconds, chunkCount: chunks) { index in
            try await library.smoothMotionChunk(itemId: id, index: index)
        }
        track.prefetch(at: startSeconds)
        AppLogger.filmPlayer.info(
            "Smooth Motion: server track, \(chunks, privacy: .public) chunks of \(chunkSeconds, format: .fixed(precision: 0), privacy: .public) s at \(status.frameRate ?? 0, format: .fixed(precision: 3), privacy: .public) fps")
        return AnalysisTrackFieldProvider(lookup: track, frameRate: status.frameRate, inflate: AnalysisDeflate.inflate)
    }

    /// A film name as a file name: no path separators.
    static func fileName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }
}
