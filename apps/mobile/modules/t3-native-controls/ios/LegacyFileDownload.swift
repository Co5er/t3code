import Foundation

/// A single cancellable download for iOS 14. URLSession removes the file as soon
/// as the completion handler returns, so move it before resuming the caller.
final class LegacyFileDownload: @unchecked Sendable {
  private let lock = NSLock()
  private var transfer: URLSessionDownloadTask?

  func copy(_ url: URL, to destination: URL) async throws -> String? {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let task = URLSession.shared.downloadTask(with: url) { file, response, error in
          do {
            if let error { throw error }
            guard let file, let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: file, to: destination)
            continuation.resume(returning: http.mimeType)
          } catch {
            continuation.resume(throwing: error)
          }
        }
        lock.withLock { transfer = task }
        // Cancellation may have happened before the transfer was installed.
        if Task.isCancelled { task.cancel() }
        task.resume()
      }
    } onCancel: {
      self.lock.withLock { self.transfer }?.cancel()
    }
  }
}
