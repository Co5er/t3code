import Foundation
import Network
import T3Tsnet
import UIKit

/// Coordinates the embedded official Tailscale (`tsnet`) engine, physical interface
/// tracking (`NWPathMonitor` -> `IP_BOUND_IF`), and loopback reverse-bridge URL rewriting
/// for `*.ts.net` and `100.64.0.0/10` hosts.
public final class T3TailscaleCoordinator {
  public static let shared = T3TailscaleCoordinator()

  public static let statusDidChangeNotification = Notification.Name("T3TailscaleStatusDidChange")

  private enum DefaultsKey {
    static let enabled = "t3.tailscale.builtin.enabled"
    static let hostname = "t3.tailscale.builtin.hostname"
  }

  private let lock = NSLock()
  private let pathQueue = DispatchQueue(label: "com.t3tools.tailscale.path-monitor")
  private let workQueue = DispatchQueue(label: "com.t3tools.tailscale.engine", qos: .userInitiated)
  private var pathMonitor: NWPathMonitor?
  private var currentPhysicalInterface: String = ""
  private var bridgePort: Int = 0
  private var bridgeToken: String = ""
  private var installedTransportHooks = false
  private var pollTimer: DispatchSourceTimer?
  private var lastStatusJSON: String = ""

  private init() {}

  public var isEnabled: Bool {
    UserDefaults.standard.bool(forKey: DefaultsKey.enabled)
  }

  public var hostname: String {
    let raw = UserDefaults.standard.string(forKey: DefaultsKey.hostname)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !raw.isEmpty {
      return raw
    }
    return Self.defaultHostname()
  }

  public func setHostname(_ value: String) {
    let cleaned = Self.sanitizeHostname(value)
    UserDefaults.standard.set(cleaned, forKey: DefaultsKey.hostname)
  }

  /// Called once during `application(_:didFinishLaunchingWithOptions:)`.
  public func installOnLaunch() {
    let shouldInstall = withLock { () -> Bool in
      if installedTransportHooks { return false }
      installedTransportHooks = true
      return true
    }
    guard shouldInstall else { return }

    URLProtocol.registerClass(T3TailscaleURLProtocol.self)
    T3TailscaleInstallHTTPInterceptor { request in
      T3TailscaleCoordinator.shared.rewriteRequestIfTailscale(request)
    }
    startPathMonitor()

    if isEnabled {
      workQueue.async {
        _ = self.startSync(authKey: nil)
      }
    }
  }

  public func handleForeground() {
    let iface = withLock { currentPhysicalInterface }
    if !iface.isEmpty {
      workQueue.async {
        iface.withCString { T3TsnetSetDefaultInterface($0) }
      }
    }
    if isEnabled {
      let port = withLock { bridgePort }
      if port == 0 {
        workQueue.async {
          _ = self.startSync(authKey: nil)
        }
      } else {
        refreshAndNotifyStatus()
      }
    }
  }

  public func setEnabled(_ enabled: Bool, completion: @escaping ([String: Any]) -> Void) {
    UserDefaults.standard.set(enabled, forKey: DefaultsKey.enabled)
    workQueue.async {
      if enabled {
        _ = self.startSync(authKey: nil)
      } else {
        self.stopSync()
      }
      let status = self.getStatusDictionarySync()
      self.notifyStatus(status)
      completion(status)
    }
  }

  public func start(authKey: String?, completion: @escaping ([String: Any]) -> Void) {
    UserDefaults.standard.set(true, forKey: DefaultsKey.enabled)
    workQueue.async {
      _ = self.startSync(authKey: authKey)
      let status = self.getStatusDictionarySync()
      self.notifyStatus(status)
      completion(status)
    }
  }

  public func stop(completion: @escaping ([String: Any]) -> Void) {
    UserDefaults.standard.set(false, forKey: DefaultsKey.enabled)
    workQueue.async {
      self.stopSync()
      let status = self.getStatusDictionarySync()
      self.notifyStatus(status)
      completion(status)
    }
  }

  public func logout(completion: @escaping ([String: Any]) -> Void) {
    UserDefaults.standard.set(false, forKey: DefaultsKey.enabled)
    workQueue.async {
      self.stopPolling()
      self.withLock {
        self.bridgePort = 0
        self.bridgeToken = ""
      }
      _ = Self.takeCString(T3TsnetLogout())
      let status = self.getStatusDictionarySync()
      self.notifyStatus(status)
      completion(status)
    }
  }

  public func getStatus(completion: @escaping ([String: Any]) -> Void) {
    workQueue.async {
      let status = self.getStatusDictionarySync()
      completion(status)
    }
  }

  public func ping(_ hostOrIP: String, completion: @escaping ([String: Any]) -> Void) {
    workQueue.async {
      let json = hostOrIP.withCString { Self.takeCString(T3TsnetPingJSON($0)) }
      completion(Self.decodeJSONDictionary(json))
    }
  }

  /// Rewrites a Tailscale `http`/`https`/`ws`/`wss` URL to the local loopback reverse bridge
  /// when Built-in Tailscale is active; returns `nil` for non-Tailscale URLs or when disabled.
  public func rewriteURLIfTailscale(_ url: URL) -> URL? {
    let (port, token) = withLock { (bridgePort, bridgeToken) }
    guard port > 0, !token.isEmpty else { return nil }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
          let rawScheme = components.scheme?.lowercased(),
          ["http", "https", "ws", "wss"].contains(rawScheme),
          let host = components.host,
          !host.isEmpty else {
      return nil
    }
    // Never rewrite already-bridged loopback URLs.
    if host == "127.0.0.1" || host.lowercased() == "localhost" || host == "::1" {
      return nil
    }
    guard Self.isTailscaleHost(host) else {
      return nil
    }

    let localScheme = (rawScheme == "ws" || rawScheme == "wss") ? "ws" : "http"
    let formattedHost = host.contains(":") ? "[\(host)]" : host
    let hostPort: String
    if let explicitPort = components.port {
      hostPort = "\(formattedHost):\(explicitPort)"
    } else {
      hostPort = formattedHost
    }
    let encodedHostPort = hostPort.addingPercentEncoding(withAllowedCharacters: Self.hostPortAllowed) ?? hostPort
    var encodedPath = components.percentEncodedPath
    if encodedPath.isEmpty {
      encodedPath = "/"
    } else if !encodedPath.hasPrefix("/") {
      encodedPath = "/" + encodedPath
    }
    let querySuffix: String
    if let query = components.percentEncodedQuery, !query.isEmpty {
      querySuffix = "?\(query)"
    } else {
      querySuffix = ""
    }
    let rewrittenString = "\(localScheme)://127.0.0.1:\(port)/_t3ts/\(token)/\(rawScheme)/\(encodedHostPort)\(encodedPath)\(querySuffix)"
    return URL(string: rewrittenString)
  }

  public func rewriteRequestIfTailscale(_ request: URLRequest) -> URLRequest? {
    guard let url = request.url, let rewritten = rewriteURLIfTailscale(url) else {
      return nil
    }
    guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
      return nil
    }
    mutable.url = rewritten
    return mutable as URLRequest
  }

  // MARK: - Tailscale Host Classification

  private static let hostPortAllowed: CharacterSet = {
    var set = CharacterSet.urlPathAllowed
    set.remove(charactersIn: "/?#")
    return set
  }()

  public static func isTailscaleHost(_ host: String) -> Bool {
    var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while trimmed.hasSuffix(".") {
      trimmed.removeLast()
    }
    if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
      trimmed = String(trimmed.dropFirst().dropLast())
    }
    if trimmed.isEmpty { return false }
    if trimmed.hasSuffix(".ts.net") {
      return true
    }
    if let v4 = IPv4Address(trimmed) {
      let bytes = v4.rawValue
      // 100.64.0.0/10 (RFC 6598 CGNAT used by Tailscale)
      return bytes.count == 4 && bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127
    }
    if let v6 = IPv6Address(trimmed) {
      let bytes = v6.rawValue
      // fd7a:115c:a1e0::/48 (Tailscale ULA)
      return bytes.count == 16 &&
        bytes[0] == 0xfd && bytes[1] == 0x7a &&
        bytes[2] == 0x11 && bytes[3] == 0x5c &&
        bytes[4] == 0xa1 && bytes[5] == 0xe0
    }
    return false
  }

  // MARK: - Private Engine Lifecycle

  private func startSync(authKey: String?) -> [String: Any] {
    let stateDir = stateDirectoryPath()
    let host = hostname
    let key = authKey ?? ""
    let iface = withLock { currentPhysicalInterface }

    let rawJSON: String = stateDir.withCString { cDir in
      host.withCString { cHost in
        key.withCString { cKey in
          iface.withCString { cIf in
            Self.takeCString(T3TsnetStart(cDir, cHost, cKey, cIf))
          }
        }
      }
    }

    let dict = Self.decodeJSONDictionary(rawJSON)
    if let ok = dict["ok"] as? Bool, ok,
       let port = dict["bridgePort"] as? Int,
       let token = dict["token"] as? String {
      withLock {
        bridgePort = port
        bridgeToken = token
      }
      startPolling()
    }
    return dict
  }

  private func stopSync() {
    stopPolling()
    withLock {
      bridgePort = 0
      bridgeToken = ""
    }
    T3TsnetStop()
  }

  private func getStatusDictionarySync() -> [String: Any] {
    let rawJSON = Self.takeCString(T3TsnetGetStatusJSON())
    var dict = Self.decodeJSONDictionary(rawJSON)
    dict["enabled"] = isEnabled
    dict["hostname"] = hostname
    return dict
  }

  private func startPolling() {
    stopPolling()
    let timer = DispatchSource.makeTimerSource(queue: workQueue)
    timer.schedule(deadline: .now() + 1.0, repeating: 2.0)
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      let raw = Self.takeCString(T3TsnetGetStatusJSON())
      let changed = self.withLock { () -> Bool in
        if raw == self.lastStatusJSON { return false }
        self.lastStatusJSON = raw
        return true
      }
      if changed {
        var dict = Self.decodeJSONDictionary(raw)
        dict["enabled"] = self.isEnabled
        dict["hostname"] = self.hostname
        self.notifyStatus(dict)
      }
    }
    withLock { pollTimer = timer }
    timer.resume()
  }

  private func stopPolling() {
    let timer = withLock { () -> DispatchSourceTimer? in
      let current = pollTimer
      pollTimer = nil
      lastStatusJSON = ""
      return current
    }
    timer?.cancel()
  }

  private func refreshAndNotifyStatus() {
    workQueue.async {
      let status = self.getStatusDictionarySync()
      self.notifyStatus(status)
    }
  }

  private func notifyStatus(_ status: [String: Any]) {
    DispatchQueue.main.async {
      NotificationCenter.default.post(
        name: Self.statusDidChangeNotification,
        object: self,
        userInfo: status
      )
    }
  }

  private func startPathMonitor() {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      guard let phys = Self.pickPhysicalInterface(from: path) else { return }
      let changed = self.withLock { () -> Bool in
        if self.currentPhysicalInterface == phys { return false }
        self.currentPhysicalInterface = phys
        return true
      }
      if changed {
        self.workQueue.async {
          phys.withCString { T3TsnetSetDefaultInterface($0) }
        }
      }
    }
    withLock { pathMonitor = monitor }
    monitor.start(queue: pathQueue)
  }

  private static func pickPhysicalInterface(from path: NWPath) -> String? {
    let preferredTypes: [NWInterface.InterfaceType] = [.wifi, .wiredEthernet, .cellular]
    for type in preferredTypes {
      if let match = path.availableInterfaces.first(where: {
        $0.type == type && !$0.name.hasPrefix("utun") && !$0.name.hasPrefix("ipsec")
      }) {
        return match.name
      }
    }
    return nil
  }

  private func stateDirectoryPath() -> String {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let dir = base.appendingPathComponent("t3-tailscale", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.path
  }

  private static func defaultHostname() -> String {
    let device = UIDevice.current.name
    let cleaned = sanitizeHostname(device)
    if cleaned.isEmpty {
      return "relay-modern-ios"
    }
    return "relay-\(cleaned)"
  }

  private static func sanitizeHostname(_ input: String) -> String {
    let lower = input.lowercased()
    var out = ""
    var lastDash = false
    for scalar in lower.unicodeScalars {
      if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
        out.unicodeScalars.append(scalar)
        lastDash = false
      } else if !lastDash && !out.isEmpty {
        out.append("-")
        lastDash = true
      }
      if out.count >= 40 { break }
    }
    while out.hasSuffix("-") { out.removeLast() }
    return out
  }

  private static func takeCString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
    guard let ptr else { return "{}" }
    defer { T3TsnetFreeString(ptr) }
    return String(cString: ptr)
  }

  private static func decodeJSONDictionary(_ json: String) -> [String: Any] {
    guard let data = json.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ["ok": false, "error": "invalid json from tsnet"]
    }
    return obj
  }

  private func withLock<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }
}

/// Zero-coupling Objective-C entry point so `T3WebSocket`, `T3PreviewTunnel`, and
/// `T3NativeControls` can rewrite Tailscale URLs via `NSClassFromString` without
/// declaring CocoaPods dependencies on `T3TailscaleNative`.
@objc(T3TailscaleBridgeHelper)
public final class T3TailscaleBridgeHelper: NSObject {
  @objc public static func rewriteURL(_ url: URL) -> URL? {
    T3TailscaleCoordinator.shared.rewriteURLIfTailscale(url)
  }
}
