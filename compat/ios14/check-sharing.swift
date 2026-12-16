import Foundation
import Network

// URLSession can wait for the first bytes before delivering the response.
// Send a small prefix, then stall so waiting for the full file fails the test.
@main
private enum ShareHeadersTest {
  static func main() async throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue(label: "test.share.headers")
    let (disconnects, signal) = AsyncStream.makeStream(of: Bool.self)
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 17, maximumLength: 8192) { data, _, _, _ in
        guard let data else { return }
        let request = String(decoding: data, as: UTF8.self)
        let response: String
        let redirect = request.hasPrefix("GET /link ")
        if redirect {
          response = "302 Found\r\nLocation: /clip.mp4\r\nContent-Length: 0"
        } else {
          precondition(request.hasPrefix("GET /clip.mp4 "))
          response = "200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 4000000000"
        }
        let headers = "HTTP/1.1 \(response)\r\nConnection: close\r\n\r\n"
        var packet = Data(headers.utf8)
        if !redirect { packet.append(Data(repeating: 0, count: 8192)) }
        connection.send(content: packet, completion: .contentProcessed { _ in
          if redirect { return connection.cancel() }
          connection.receive(minimumIncompleteLength: 8192, maximumLength: 16384) { _, _, eof, error in
            signal.yield(eof || error != nil)
            connection.cancel()
          }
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
    var iterator = disconnects.makeAsyncIterator()
    let stopped = await iterator.next()
    precondition(stopped == true)
    print("Sharing followed the redirect, read the 4 GB file size and disconnected after an 8 KiB prefix")
  }
}
