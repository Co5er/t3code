import Foundation
import WebKit

/// WebKit before iOS 17 cannot attach a proxy to a website data store. Only
/// the private preview schemes use this session. Ordinary browsing stays in
/// WebKit and each environment gets its own ephemeral cookies and cache.
@MainActor
final class T3PreviewSession: NSObject, WKURLSchemeHandler, @preconcurrency URLSessionDataDelegate {
  private let port: UInt16
  private var loads: [Int: WKURLSchemeTask] = [:]
  private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
  private lazy var session = URLSession(
    configuration: Self.configuration(port: port), delegate: self, delegateQueue: .main
  )

  init(port: UInt16) { self.port = port }

  nonisolated static func configuration(port: UInt16) -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [
      "SOCKSEnable": 1, "SOCKSProxy": "127.0.0.1", "SOCKSPort": Int(port)
    ]
    return config
  }

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    var request = task.request
    guard let url = request.url, let target = T3Loopback.transport(url) else {
      task.didFailWithError(URLError(.unsupportedURL))
      return
    }
    request.url = target
    // A custom-scheme origin isn't accepted by development servers. Translate
    // only our own origins, never make an external origin look local.
    for header in ["Origin", "Referer"] {
      if let raw = request.value(forHTTPHeaderField: header),
        let source = URL(string: raw), let original = T3Loopback.transport(source) {
        request.setValue(original.absoluteString, forHTTPHeaderField: header)
      }
    }
    let transfer = session.dataTask(with: request)
    tasks[ObjectIdentifier(task)] = transfer
    loads[transfer.taskIdentifier] = task
    transfer.resume()
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
    guard let transfer = tasks.removeValue(forKey: ObjectIdentifier(task)) else { return }
    // A stopped WKURLSchemeTask must never receive another callback.
    loads.removeValue(forKey: transfer.taskIdentifier)
    transfer.cancel()
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard loads[task.taskIdentifier] != nil, let url = request.url,
      let target = T3Loopback.transport(T3Loopback.mapped(url, legacy: true))
    else { return completionHandler(nil) }
    var next = request
    next.url = target
    completionHandler(next)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let task = loads[dataTask.taskIdentifier], let url = response.url,
      let http = response as? HTTPURLResponse,
      let visible = HTTPURLResponse(url: T3Loopback.mapped(url, legacy: true),
        statusCode: http.statusCode, httpVersion: nil, headerFields: http.allHeaderFields as? [String: String])
    else { return completionHandler(.cancel) }
    task.didReceive(visible)
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    loads[dataTask.taskIdentifier]?.didReceive(data)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let load = loads.removeValue(forKey: task.taskIdentifier) else { return }
    tasks.removeValue(forKey: ObjectIdentifier(load))
    if let error { load.didFailWithError(error) } else { load.didFinish() }
  }
}
