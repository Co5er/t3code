import AppKit
import Foundation
import Network
import WebKit

// A private, in-process substitute for the desktop side of a preview. It only
// serves two fixed documents and never connects to a port supplied by a page.
private final class Fixture {
  let listener: NWListener

  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let ws = NWProtocolWebSocket.Options()
    ws.autoReplyPing = true
    parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in
      connection.start(queue: .main)
      self?.read(connection, Data())
    }
  }

  private func read(_ connection: NWConnection, _ bytes: Data) {
    connection.receiveMessage { [weak self] part, context, _, error in
      guard error == nil, let part else { return }
      let tag = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
      if tag?.opcode == .ping || tag?.opcode == .pong { return self?.read(connection, bytes) ?? () }
      let data = bytes + part
      let request = String(decoding: data, as: UTF8.self)
      precondition(data.count < 16384)
      guard request.contains("\r\n\r\n") else { return self?.read(connection, data) ?? () }
      precondition(request.lowercased().contains("\r\nhost: localhost:8123\r\n"), "Unexpected host")
      let body: String
      let type: String
      if request.hasPrefix("GET /preview/ ") {
        body = "<html><head><script src=\"ready.js\"></script></head><body>Fixture</body></html>"
        type = "text/html"
      } else {
        precondition(request.hasPrefix("GET /preview/ready.js "))
        body = "document.title = 'relay-ready'"
        type = "application/javascript"
      }
      let reply = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
      let frame = NWProtocolWebSocket.Metadata(opcode: .binary)
      let response = NWConnection.ContentContext(identifier: "fixture", metadata: [frame])
      connection.send(content: Data(reply.utf8), contentContext: response, isComplete: true,
        completion: .contentProcessed { error in
          precondition(error == nil)
          connection.cancel()
        })
    }
  }
}

@main
@MainActor
private final class PreviewProbe: NSObject, WKNavigationDelegate {
  private var webView: WKWebView?
  private var tunnel: T3SocksListener?
  private let fixture = try! Fixture()

  private func start() {
    for raw in ["http://localhost:8123/path%20ok?q=x%2Fy#fragment", "https://localhost:8443/a"] {
      let url = URL(string: raw)!
      let legacy = T3Loopback.mapped(url, legacy: true)
      let modern = T3Loopback.mapped(url, legacy: false)
      precondition(T3Loopback.transport(legacy) == modern)
      precondition(T3Loopback.shown(legacy) == url && T3Loopback.shown(modern) == url)
    }
    for host in ["127.0.0.1", "[::1]", "app.localhost"] {
      let url = URL(string: "http://\(host):8081")!
      precondition(T3Loopback.mapped(url, legacy: true).scheme == "t3-http")
    }
    let external = URL(string: "https://example.org/path")!
    precondition(T3Loopback.mapped(external, legacy: true) == external)
    for raw in ["t3-http://example.org", "t3-http://t3lo.test.example.org", "t3-http://login@t3lo.test", "t3-https://t3lo.test:0", "file:///"] {
      precondition(T3Loopback.transport(URL(string: raw)!) == nil)
    }
    print("Preview address mapping and exclusions passed")
    fixture.listener.stateUpdateHandler = { [weak self] state in
      guard case .ready = state else { return }
      DispatchQueue.main.async { self?.startTunnel() }
    }
    fixture.listener.start(queue: .main)
  }

  private func startTunnel() {
    guard let port = fixture.listener.port else { preconditionFailure("No fixture port") }
    let tunnel = T3SocksListener(requestAccess: { reply in
      reply("ws://127.0.0.1:\(port.rawValue)/api/preview/tunnel")
    })
    self.tunnel = tunnel
    tunnel.start(onReady: { [weak self] port in
      DispatchQueue.main.async { self?.load(port: port) }
    })
  }

  private func load(port: UInt16) {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let handler = T3PreviewSession(port: port)
    for scheme in T3Loopback.schemes.keys { config.setURLSchemeHandler(handler, forURLScheme: scheme) }
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
    view.navigationDelegate = self
    webView = view
    let request = URLRequest(url: URL(string: "t3-http://t3lo.test:8123/preview/")!)
    view.load(request)
    view.stopLoading()
    view.load(request)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    webView.evaluateJavaScript("document.title") { title, error in
      guard error == nil, (title as? String) == "relay-ready" else {
        print("Fixture script missing", T3TunnelDiagnostics.shared.summary)
        exit(1)
      }
      print("WebKit loaded HTML and a relative script through the T3 SOCKS and WebSocket path")
      exit(0)
    }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if (error as NSError).code == NSURLErrorCancelled { return }
    print("Load failed", (error as NSError).code, T3TunnelDiagnostics.shared.summary)
    exit(1)
  }

  static func main() {
    _ = NSApplication.shared
    let probe = PreviewProbe()
    probe.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 35) {
      print("Preview timed out", T3TunnelDiagnostics.shared.summary)
      exit(1)
    }
    withExtendedLifetime(probe) { RunLoop.main.run() }
    exit(1)
  }
}
