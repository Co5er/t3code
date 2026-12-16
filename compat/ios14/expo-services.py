"""Backport Apple service APIs in the disposable Expo 58 device checkout."""
import json
from pathlib import Path
import re
import sys

versions = {
    "expo-application": "58.1.2",
    "expo-audio": "58.0.12",
    "expo-camera": "58.0.14",
    "expo-image-picker": "58.0.10",
    "expo-notifications": "58.1.9",
    "expo-updates": "58.0.22",
    "expo-app-metrics": "58.0.15",
    "expo-observe": "58.0.19",
}

if sys.argv[1:] == ["--packages"]:
    for name, version in versions.items():
        print(f"{name}@{version}")
    sys.exit(0)

modules, metrics = map(Path, sys.argv[1:])
roots = {name: (metrics if name == "expo-app-metrics" else modules / name).resolve()
         for name in versions}
for name, root in roots.items():
    package = json.loads((root / "package.json").read_text(encoding="utf-8"))
    if (package["name"], package["version"]) != (name, versions[name]):
        raise ValueError(f"Review {name} before applying the iOS 14 adapters")

changes = {}


def update(package, file, *edits):
    path = roots["expo-" + package] / "ios" / file
    source = path.read_text(encoding="utf-8")
    for before, after in edits:
        if source.count(before) != 1:
            raise ValueError(f"Unexpected {file} source around {before[:60]}")
        source = source.replace(before, after)
    changes[path] = source


# iOS 14 has no verified AppTransaction. Do not infer production or sandbox
# from an unverified receipt. The existing module returns nil for unknown.
update("application", "ApplicationModule.swift",
       ("guard case .verified(let transaction)", "guard #available(iOS 16.0, *), case .verified(let transaction)"),
       ("  static func storeEnvironment", "  @available(iOS 16.0, *)\n  static func storeEnvironment"))

update("notifications", "ExpoNotifications/Notifications/NotificationRecords.swift",
       ("  public init(from interruptionLevel:", "  @available(iOS 15.0, *)\n  public init(from interruptionLevel:"),
       ("  func toUNNotificationInterruptionLevel", "  @available(iOS 15.0, *)\n  func toUNNotificationInterruptionLevel"),
       ("    self.interruptionLevel = InterruptionLevelEnum(from: request.content.interruptionLevel)",
        """    if #available(iOS 15.0, *) {
      self.interruptionLevel = InterruptionLevelEnum(from: request.content.interruptionLevel)
    }"""),
       ("if let interruptionLevel = interruptionLevel {", "if #available(iOS 15.0, *), let interruptionLevel {"))

update("image-picker", "ImagePickerModule.swift",
       ("    configuration.selection = options.orderedSelection ? .ordered : .default",
        """    if #available(iOS 15.0, *) {
      configuration.selection = options.orderedSelection ? .ordered : .default
    }"""))

# The lock is only ever used with one Bool, synchronously. Preserve atomic
# reads and writes even when an interruption races a recording state change.
update("audio", "AudioModule.swift",
       ("import os", """import Foundation

private final class AudioEnabledFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var enabled = true

  func withLock<T>(_ operation: (inout Bool) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return operation(&enabled)
  }
}"""),
       ("OSAllocatedUnfairLock(initialState: true)", "AudioEnabledFlag()"))
update("audio", "AudioRecorder.swift", ("ref.url.path(percentEncoded: false)", "ref.url.path"))
update("audio", "AudioUtils.swift",
       ("    return AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: [.tracks, .duration])",
        """    if #available(iOS 15.0, *) {
      return AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: [.tracks, .duration])
    }
    return AVPlayerItem(asset: asset, automaticallyLoadedAssetKeys: ["tracks", "duration"])"""))

update("camera", "Current/BarcodeScannerUtils.swift",
       ("    let validTypes = [", "    var validTypes = ["),
       ('      "codabar": AVMetadataObject.ObjectType.codabar\n    ]',
        """    ]
    if #available(iOS 15.4, *) {
      validTypes["codabar"] = .codabar
    }"""))
update("camera", "Common/DeviceDiscovery.swift",
       ("  private var macroBackCamera: AVCaptureDevice? {",
        """  private var macroBackCamera: AVCaptureDevice? {
    guard #available(iOS 15.0, *) else { return nil }"""))

# Listen to exactly this session, as the async sequence does on newer iOS.
# Use selector-based observation so the center never owns the manager.
update("camera", "Current/CameraSessionManager.swift",
       ("    runtimeErrorTask?.cancel()\n    runtimeErrorTask = nil", "    removeErrorNotification()"),
       ("    runtimeErrorTask?.cancel()\n    runtimeErrorTask = Task {",
        """    removeErrorNotification()
    guard #available(iOS 15.0, *) else {
      NotificationCenter.default.addObserver(
        self, selector: #selector(runtimeError(_:)), name: .AVCaptureSessionRuntimeError, object: session
      )
      return
    }
    runtimeErrorTask = Task {"""),
       ("""        delegate.sessionQueue.async {
          if !self.session.isRunning {
            self.session.startRunning()
          }
          self.updateSessionAudioIsMuted()
        }
        delegate.onMountError(["message": "Camera session was reset"])""", "        restartAfterReset(delegate)"),
       ("  deinit {\n    runtimeErrorTask?.cancel()\n  }",
        """  @objc private func runtimeError(_ note: Notification) {
    guard let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError,
          error.code == .mediaServicesWereReset, let delegate else { return }
    restartAfterReset(delegate)
  }

  private func restartAfterReset(_ delegate: CameraSessionManagerDelegate) {
    delegate.sessionQueue.async {
      if !self.session.isRunning { self.session.startRunning() }
      self.updateSessionAudioIsMuted()
    }
    delegate.onMountError(["message": "Camera session was reset"])
  }

  private func removeErrorNotification() {
    runtimeErrorTask?.cancel()
    runtimeErrorTask = nil
    NotificationCenter.default.removeObserver(self, name: .AVCaptureSessionRuntimeError, object: session)
  }

  deinit {
    removeErrorNotification()
  }"""))

update("updates", "EXUpdates/UpdatesStateMachine.swift",
       ("rollback?.commitTime ?? Date.now", "rollback?.commitTime ?? Date()"),
       ("$0.downloadStartTime = Date.now", "$0.downloadStartTime = Date()"),
       ("$0.downloadFinishTime = Date.now", "$0.downloadFinishTime = Date()"))

update("app-metrics", "Network/NetworkPath.swift",
       ("    return NetworkPath(", """    let reason: UnsatisfiedReason?
    if #available(iOS 14.2, *), path.status != .satisfied {
      reason = UnsatisfiedReason.from(path.unsatisfiedReason)
    } else {
      reason = nil
    }
    return NetworkPath("""),
       ("path.status == .satisfied ? nil : UnsatisfiedReason.from(path.unsatisfiedReason)", "reason"),
       ("  fileprivate static func from(_ reason: NWPath.UnsatisfiedReason)",
        "  @available(iOS 14.2, *)\n  fileprivate static func from(_ reason: NWPath.UnsatisfiedReason)"))
update("app-metrics", "Memory/MemoryUsageSnapshot.swift",
       ("import Darwin", "import Darwin\nimport Foundation"),
       *((f"{field}.formatted(.byteCount(style: .memory))",
          f"ByteCountFormatter.string(fromByteCount: Int64(clamping: {field}), countStyle: .memory)")
         for field in ("memoryFootprint", "residentSize", "freeMemory")))
update("app-metrics", "LogEvents/AttributeValidation.swift",
       (r"""/// `Regex<Substring>` isn't Sendable, but the values are constructed once and
/// never mutated, so sharing them across isolation domains is safe — hence
/// `nonisolated(unsafe)`.
nonisolated(unsafe) private let reservedAttributePatterns: [Regex<Substring>] = [
  /^expo\..+/,
  /^session\.id$/,
  /^event\.name$/,
]""", """private func isReservedAttribute(_ key: String) -> Bool {
  key == "session.id" || key == "event.name" ||
    (key.hasPrefix("expo.") && key != "expo." && !key.contains(where: { $0.isNewline }))
}"""),
       ("reservedAttributePatterns.contains(where: { trimmedKey.wholeMatch(of: $0) != nil })",
        "isReservedAttribute(trimmedKey)"))

# Replace only Swift's property, leaving Date.now() in JS-facing diagnostics
# intact. The network timestamps and log records retain their milliseconds.
for path in (metrics / "ios").rglob("*.swift"):
    if "Tests" in path.parts:
        continue
    source = path.read_text(encoding="utf-8")
    adapted = re.sub(r"\bDate\.now\b(?!\()", "Date()", source)
    adapted = adapted.replace(".ISO8601Format(.init(includingFractionalSeconds: true))",
                              ".relayTimestamp(fractional: true)")
    adapted = adapted.replace(".ISO8601Format()", ".relayTimestamp()")
    if source != adapted:
        changes[path.resolve()] = adapted
# Observe reads the timestamps emitted by AppMetrics. Keep the same codec in
# both modules without exposing additional public API to Expo.
dispatch = roots["expo-observe"] / "ios/Observability.swift"
source = dispatch.read_text(encoding="utf-8")
assignment = "ObserveUserDefaults.lastDispatchDate = Date.now"
if source.count(assignment) != 6:
    raise ValueError("Review Expo Observe dispatch dates")
changes[dispatch] = source.replace(assignment, "ObserveUserDefaults.lastDispatchDate = Date()")
update("observe", "ObserveUserDefaults.swift",
       ("newValue?.ISO8601Format()", "newValue?.relayTimestamp()"))
update("observe", "OpenTelemetry.swift",
       ("try? Date.ISO8601FormatStyle().parse(dateString)", "Date.relayMetricDate(from: dateString)"))
update("observe", "ObserveModule.swift",
       ('self.emit(event: "configure", payload: ["integrations": self.lastIntegrations])',
        """do {
        self.emit(event: "configure", payload: try relayObservePayload(self.lastIntegrations))
      } catch {
        observeLogger.warn("[EAS Observe] Unable to encode the integrations configuration")
      }"""))
changes[roots["expo-observe"] / "ios/ObserveModule.swift"] += (
    "\n" + Path(__file__).with_name("ObservePayload.swift").read_text(encoding="utf-8")
)
helper = Path(__file__).with_name("MetricsTimestamp.swift").read_text(encoding="utf-8")
for package, file in [("expo-app-metrics", "Metric.swift"), ("expo-observe", "OpenTelemetry.swift")]:
    changes[roots[package] / "ios" / file] += "\n" + helper

for path, source in changes.items():
    staged = path.with_suffix(".swift.tmp")
    with staged.open("x", encoding="utf-8") as target:
        target.write(source)
    staged.replace(path)
print(f"Applied iOS 14 service adapters to {len(changes)} Swift files")
