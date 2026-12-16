import Foundation
import Network

// This server sends a redirect and only the headers for the final resource.
// Waiting for, or downloading, the advertised body would fail this test.
@main
private enum ShareHeadersTest {
  static func main() async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue(label: "test.share.headers")
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 17, maximumLength: 8192) { data, _, _, _ in
        guard let data else { return }
        let request = String(decoding: data, as: UTF8.self)
        let response: String
        if request.hasPrefix("GET /link ") {
          response = "302 Found\r\nLocation: /clip.mp4\r\nContent-Length: 0"
        } else {
          precondition(request.hasPrefix("GET /clip.mp4 "))
          response = "200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 4000000000"
        }
        let headers = "HTTP/1.1 \(response)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(headers.utf8), completion: .contentProcessed { _ in
          connection.receive(minimumIncompleteLength: 1, maximumLength: 16) { _, _, _, _ in connection.cancel() }
        })
      }
    }
    defer { listener.cancel() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) { fatalError("Sharing test timed out") }
    let port: UInt16 = await withCheckedContinuation { continuation in
      listener.stateUpdateHandler = { state in
        guard case .ready = state, let port = listener.port else { return }
        continuation.resume(returning: port.rawValue)
      }
      listener.start(queue: queue)
    }
    let url = URL(string: "http://127.0.0.1:\(port)/link")!
    let result = try await ShareHeaders.read(URLRequest(url: url, timeoutInterval: 8))
    precondition(result.url?.lastPathComponent == "clip.mp4" && result.mimeType == "video/mp4")
    precondition(result.expectedContentLength == 4_000_000_000)
    print("Sharing followed the redirect and read the advertised size without fetching the body")
  }
}
