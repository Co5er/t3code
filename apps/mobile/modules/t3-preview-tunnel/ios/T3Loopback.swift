import Foundation
import Network

/// The two hosts have the same byte length so the existing HTTP tunnel can
/// rewrite Host and absolute links without changing Content-Length.
enum T3Loopback {
  static let standInHost = "t3lo.test"
  static let schemes = ["t3-http": "http", "t3-https": "https"]

  static func isLoopbackHost(_ host: String) -> Bool {
    let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if host == "localhost" || host.hasSuffix(".localhost") { return true }
    if let address = IPv4Address(host) { return address.rawValue.first == 127 }
    if let address = IPv6Address(host) { return address.isLoopback }
    return false
  }

  static func standIn(_ url: URL) -> URL {
    if #available(iOS 17.0, *) { return mapped(url, legacy: false) }
    return mapped(url, legacy: true)
  }

  static func mapped(_ url: URL, legacy: Bool) -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = parts.host, isLoopbackHost(host) || host.lowercased() == standInHost
    else { return url }
    parts.host = standInHost
    if legacy { parts.scheme = "t3-" + scheme }
    return parts.url ?? url
  }

  /// Only the two app-owned schemes on the exact stand-in host reach the tunnel.
  static func transport(_ url: URL) -> URL? {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), let original = schemes[scheme],
      parts.host?.lowercased() == standInHost, parts.user == nil, parts.password == nil,
      (1...65535).contains(parts.port ?? 80)
    else { return nil }
    parts.scheme = original
    return parts.url
  }

  static func shown(_ url: URL) -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.host?.lowercased() == standInHost else { return url }
    if let scheme = parts.scheme, let original = schemes[scheme] { parts.scheme = original }
    parts.host = "localhost"
    return parts.url ?? url
  }
}
