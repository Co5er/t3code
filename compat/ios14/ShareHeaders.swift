import Foundation

/// Follow redirects as a GET, but stop at the final response headers. Some
/// shared media servers reject HEAD and the body can be many gigabytes.
private final class ShareHeaders: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  typealias Responses = AsyncThrowingStream<URLResponse, Error>
  private let output: Responses.Continuation

  init(_ output: Responses.Continuation) {
    self.output = output
  }

  static func read(_ request: URLRequest) async throws -> URLResponse {
    try Task.checkCancellation()
    let responses = Responses { output in
      let session = URLSession(configuration: .default, delegate: ShareHeaders(output), delegateQueue: nil)
      output.onTermination = { _ in session.invalidateAndCancel() }
      session.dataTask(with: request).resume()
    }
    for try await response in responses { return response }
    try Task.checkCancellation()
    throw URLError(.badServerResponse)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    completionHandler(.cancel)
    output.yield(response)
    output.finish()
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    // A second finish following the intentional cancellation is ignored.
    output.finish(throwing: error ?? URLError(.badServerResponse))
  }
}
