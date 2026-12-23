import Foundation

/// Transparently forwards `URLSession.shared` requests targeting Tailscale hosts
/// (`*.ts.net`, `100.64.0.0/10`, `fd7a:115c:a1e0::/48`) through the local `tsnet`
/// loopback bridge when Built-in Tailscale is enabled. Covers `expo-file-system`,
/// `expo-image`, and `LegacyFileDownload` without touching non-Tailscale traffic.
public final class T3TailscaleURLProtocol: URLProtocol, URLSessionDataDelegate {
  private static let handledPropertyKey = "T3TailscaleURLProtocolHandled"

  private var dataTask: URLSessionDataTask?
  private var originalURL: URL?

  public override class func canInit(with request: URLRequest) -> Bool {
    if URLProtocol.property(forKey: handledPropertyKey, in: request) != nil {
      return false
    }
    guard let url = request.url else { return false }
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    return T3TailscaleCoordinator.shared.rewriteURLIfTailscale(url) != nil
  }

  public override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  public override func startLoading() {
    guard let origURL = request.url,
          let rewritten = T3TailscaleCoordinator.shared.rewriteURLIfTailscale(origURL),
          let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    originalURL = origURL
    mutable.url = rewritten
    URLProtocol.setProperty(true, forKey: Self.handledPropertyKey, in: mutable)

    let config = URLSessionConfiguration.default
    config.protocolClasses = []
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    let task = session.dataTask(with: mutable as URLRequest)
    dataTask = task
    task.resume()
    session.finishTasksAndInvalidate()
  }

  public override func stopLoading() {
    dataTask?.cancel()
    dataTask = nil
  }

  public func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    if let http = response as? HTTPURLResponse,
       let origURL = originalURL,
       let restored = HTTPURLResponse(
         url: origURL,
         statusCode: http.statusCode,
         httpVersion: nil,
         headerFields: http.allHeaderFields as? [String: String]
       ) {
      client?.urlProtocol(self, didReceive: restored, cacheStoragePolicy: .notAllowed)
    } else {
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    completionHandler(.allow)
  }

  public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    client?.urlProtocol(self, didLoad: data)
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if let error {
      client?.urlProtocol(self, didFailWithError: error)
    } else {
      client?.urlProtocolDidFinishLoading(self)
    }
  }
}
