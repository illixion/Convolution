/*
 Hypnos - AI 3D benchmark on the debug server

 `ai3dBench` runs Vergence's `AI3DBenchmark` (the live AI 3D pipeline, headless)
 over the clips in Documents/AI3DBench, per installed depth model, in the
 background; `ai3dBenchResults` reads progress and the reports, `ai3dBenchStop`
 ends it. The picture it renders is shown over the main window while it runs, so
 the compositor's share is counted. Test clips only: put there with
 `devicectl device copy to`, made with ffmpeg. No user media, titles or paths
 in any reply.
 */

#if os(visionOS)

import AVFoundation
import DebugTrace
import Observation
import RealityKit
import SwiftUI
import VergenceApple

/// The renderer being benchmarked, for the main window to show.
@MainActor @Observable
final class AI3DBenchmarkStage {
    static let shared = AI3DBenchmarkStage()
    var renderer: AVSampleBufferVideoRenderer?
    /// Main windows showing `AI3DBenchmarkScreen`; with none, nothing would
    /// ever ask the renderer for frames, so the run uses an off-screen one.
    @ObservationIgnored var screens = 0
}

/// The benchmark's picture, over the main window while a run lasts.
struct AI3DBenchmarkScreen: View {
    private var stage = AI3DBenchmarkStage.shared

    var body: some View {
        Group {
            if let renderer = stage.renderer {
                RealityView { content in
                    let entity = Entity()
                    var component = VideoPlayerComponent(videoRenderer: renderer)
                    component.desiredViewingMode = .stereo
                    component.isPassthroughTintingEnabled = false
                    entity.components.set(component)
                    entity.scale = SIMD3(repeating: 0.4)
                    content.add(entity)
                }
                .id(ObjectIdentifier(renderer))
                .frame(depth: 0, alignment: .front)
                .allowsHitTesting(false)
            }
        }
        .onAppear { stage.screens += 1 }
        .onDisappear { stage.screens -= 1 }
    }
}

@MainActor
enum AI3DBenchmarkDebugEndpoints {
    private static var registered = false
    private static var task: Task<Void, Never>?
    private static var reports: [AI3DBenchmark.Report] = []
    private static var status = "idle"
    private static var errors: [String] = []

    static var clipFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI3DBench", isDirectory: true)
    }

    struct Reply: Encodable {
        var status: String
        var running: Bool
        var models: [String]
        var clips: [String]
        var errors: [String]
        var table: String
        var reports: [AI3DBenchmark.Report]
    }

    private static func reply() -> Reply {
        Reply(status: status, running: task != nil,
              models: AI3DBenchmark.installedModels().map { $0.deletingPathExtension().lastPathComponent },
              clips: clipFiles().map(\.lastPathComponent), errors: errors,
              table: AI3DBenchmark.table(reports), reports: reports)
    }

    private static func clipFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: clipFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func register() {
        guard !registered else { return }
        registered = true
        DebugSurface.shared.register([
            .command("ai3dBench", "Run the AI 3D benchmark over the clips in Documents/AI3DBench in the background: the "
                     + "live pipeline (decode, depth model, warp, pixel transfer) per clip and installed model, with "
                     + "delivered fps, per-stage ms and thermal state. Read ai3dBenchResults for progress. Close other "
                     + "AI 3D windows first and keep the app in front: it stops counting in the background.",
                     parameters: [
                        .string("clips", "comma-separated clip name prefixes (e.g. 1080p60,2160p30); default all"),
                        .string("model", "only models whose name contains this"),
                        .number("seconds", "measured seconds per clip (default 8)", range: 3 ... 900),
                        .number("warmup", "seconds played first, not measured (default 3)", range: 1 ... 30),
                        .boolean("cap", "cap the decoded picture at 1080p60, as AI 3D does (default false)"),
                        .boolean("show", "show the picture over the main window (default true)"),
                        .boolean("append", "keep earlier reports (default false)"),
                     ]) { args in
                await start(clips: args.string("clips"), model: args.string("model"),
                      seconds: args.double("seconds") ?? 8, warmup: args.double("warmup") ?? 3,
                      cap: args.bool("cap") ?? false, show: args.bool("show") ?? true,
                      append: args.bool("append") ?? false)
                return await reply()
            },
            .query("ai3dBenchResults", "The AI 3D benchmark's progress, table and full reports, plus the installed "
                   + "models and test clips.") { _ in
                await reply()
            },
            .command("ai3dBenchStop", "End a running AI 3D benchmark.") { _ in
                await task?.cancel()
                return await reply()
            },
        ])
    }

    private static func start(clips: String?, model: String?, seconds: Double, warmup: Double, cap: Bool,
                              show: Bool, append: Bool) {
        guard task == nil else { return }
        let prefixes = (clips ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // In the order asked for, so a sustained clip can be last.
        let files = clipFiles()
        let chosen = prefixes.isEmpty ? files : prefixes.compactMap { prefix in
            files.first { $0.lastPathComponent.hasPrefix(prefix) }
        }
        let models = AI3DBenchmark.installedModels().filter {
            model.map($0.lastPathComponent.localizedCaseInsensitiveContains) ?? true
        }
        errors = []
        if !append { reports = [] }
        guard !chosen.isEmpty, !models.isEmpty else {
            status = chosen.isEmpty ? "no clips in Documents/AI3DBench" : "no depth model installed"
            return
        }
        status = "starting"
        task = Task {
            var options = AI3DBenchmark.Options(seconds: seconds, warmupSeconds: warmup, capsPicture: cap)
            if show, AI3DBenchmarkStage.shared.screens > 0 {
                options.attach = { AI3DBenchmarkStage.shared.renderer = $0 }
            }
            let total = chosen.count * models.count
            var done = 0
            for url in models {
                for clip in chosen {
                    guard !Task.isCancelled else { break }
                    status = "running \(done + 1) of \(total): \(clip.lastPathComponent), \(url.deletingPathExtension().lastPathComponent)"
                    AppLogger.videoWindow.info("AI 3D benchmark: \(status, privacy: .public)")
                    do {
                        reports.append(try await AI3DBenchmark.run(clip: clip, model: url, options: options))
                    } catch is CancellationError {
                        break
                    } catch {
                        errors.append("\(clip.lastPathComponent): \(error)")
                    }
                    done += 1
                }
            }
            AI3DBenchmarkStage.shared.renderer = nil
            status = Task.isCancelled ? "stopped after \(done) of \(total)" : "done, \(done) of \(total)"
            AppLogger.videoWindow.info("AI 3D benchmark: \(status, privacy: .public)")
            task = nil
        }
    }
}

#endif
