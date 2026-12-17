/*
 Hypnos - One file fetched while the app is open, with progress

 For the downloads that exist to be used at once (Share's file, a YouTube
 video that is muxed after it arrives). An offline download of a Library
 title goes through `LibraryDownloads`' background session instead, so it
 survives the app being closed.
 */

import Foundation

@MainActor
final class ForegroundDownload {
    struct Result {
        var file: URL
        var suggestedName: String?
    }

    private var task: URLSessionDownloadTask?
    private var cancelled = false

    /// Fetches `request` into a temporary file. `expectedBytes` stands in
    /// for a Content-Length the server doesn't send (an encode as it is
    /// written). `progress` gets 0...1, never 1 before the file is whole.
    func run(_ request: URLRequest, expectedBytes: Int64?, progress: @escaping @MainActor (Double?) -> Void) async throws -> Result {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("TransferStaging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let destination = staging.appendingPathComponent(UUID().uuidString)

        let outcome: Result = try await withCheckedThrowingContinuation { continuation in
            let task = URLSession.shared.downloadTask(with: request) { location, response, error in
                if let error { continuation.resume(throwing: error); return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                guard let location, (200..<300).contains(status) else {
                    continuation.resume(throwing: URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey:
                        String(localized: "The server returned HTTP \(status).", comment: "Download error; the argument is an HTTP status code")]))
                    return
                }
                do {
                    try FileManager.default.moveItem(at: location, to: destination)
                    continuation.resume(returning: Result(file: destination, suggestedName: response?.suggestedFilename))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            self.task = task
            if cancelled { task.cancel() } else { task.resume() }
            Task { @MainActor [weak task] in
                while let task, task.state == .running || task.state == .suspended {
                    let total = task.countOfBytesExpectedToReceive > 0 ? task.countOfBytesExpectedToReceive : (expectedBytes ?? 0)
                    if total > 0 {
                        progress(min(0.99, Double(task.countOfBytesReceived) / Double(total)))
                    } else {
                        progress(nil)
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
        progress(1)
        return outcome
    }

    func cancel() {
        cancelled = true
        task?.cancel()
    }
}
