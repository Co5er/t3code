#!/usr/bin/env bash
# Compile the affected Apple APIs on the device target before building Hermes.
set -euo pipefail
probe="$(mktemp -d)"
python3 compat/ios14/expo-services.py --packages > "$probe/packages"
while read -r spec; do
  name="${spec%@*}"
  version="${spec#*@}"
  mkdir "$probe/$name"
  digest="$(awk -v spec="$spec:" '$1 == spec && NF == 1 {getline; sub(/}$/, "", $3); print $3; exit}' pnpm-lock.yaml)"
  curl -fsSL --retry 3 "https://registry.npmjs.org/$name/-/$name-$version.tgz" -o "$probe/$name.tgz"
  test "sha512-$(openssl dgst -sha512 -binary "$probe/$name.tgz" | openssl base64 -A)" = "$digest"
  tar -xzf "$probe/$name.tgz" --strip-components=1 -C "$probe/$name"
done < "$probe/packages"
python3 compat/ios14/expo-services.py "$probe" "$probe/expo-app-metrics"

metrics="$probe/expo-app-metrics/ios"
camera="$probe/expo-camera/ios"
audio="$probe/expo-audio/ios"
notifications="$probe/expo-notifications/ios/ExpoNotifications/Notifications/NotificationRecords.swift"
{
  cat compat/ios14/MetricsTimestamp.swift
  sed -n '/^private func nsFromISOString(/,/^}/p' "$probe/expo-observe/ios/OpenTelemetry.swift"
  sed -n '/^private final class AudioEnabledFlag/,/^}$/p' "$audio/AudioModule.swift"
  sed -n '/^private func isReservedAttribute/,/^}$/p' "$metrics/LogEvents/AttributeValidation.swift"
} > "$probe/helpers.swift"
{
  cat <<'SWIFT'
import UserNotifications
import Foundation
import PhotosUI
import StoreKit
@preconcurrency import AVFoundation
protocol Enumerable {}
SWIFT
  sed -n '/^enum InterruptionLevelEnum/,/^}$/p' "$notifications"
  echo 'struct NotificationFixture { var interruptionLevel: InterruptionLevelEnum?'
  echo 'mutating func read(_ request: UNNotificationRequest) {'
  sed -n '/^    if #available(iOS 15.0, \*) {$/,/^    }$/p' "$notifications" | grep -B 1 -A 1 'self.interruptionLevel ='
  echo '}'
  echo 'func write(_ content: UNMutableNotificationContent) {'
  sed -n '/if #available(iOS 15.0, \*), let interruptionLevel {/,/^    }$/p' "$notifications"
  echo '} }'
  echo 'struct AppFixture {'
  sed -n '/^  func getStoreEnvironmentAsync/,/^  static func storeEnvironment/ p' "$probe/expo-application/ios/ApplicationModule.swift"
  sed -n '/^  static func storeEnvironment/,/^  }$/p' "$probe/expo-application/ios/ApplicationModule.swift" | tail -n +2
  echo '}'
  echo 'struct PickerOptions { let orderedSelection: Bool }'
  echo 'func picker(_ options: PickerOptions, _ configuration: inout PHPickerConfiguration) {'
  grep -B 1 -A 1 'configuration.selection =' "$probe/expo-image-picker/ios/ImagePickerModule.swift"
  echo '}'
  echo 'func player(_ asset: AVURLAsset) -> AVPlayerItem {'
  sed -n '/^    let asset = AVURLAsset(url: finalUrl, options: options)/,/^  }$/p' "$audio/AudioUtils.swift" | tail -n +2
  echo 'let BARCODE_TYPES_KEY = "barcodeTypes"'
  sed -n '/^class BarcodeScannerUtils {/,/^  }$/p' "$camera/Current/BarcodeScannerUtils.swift"
  echo '}'
  cat <<'SWIFT'
protocol CameraSessionManagerDelegate: AnyObject {
  var sessionQueue: DispatchQueue { get }
  func onMountError(_ value: [String:String])
}
class CameraFixture: NSObject {
  weak var delegate: CameraSessionManagerDelegate?
  let session = AVCaptureSession()
  private var runtimeErrorTask: Task<Void, Never>?
  func updateSessionAudioIsMuted() {}
SWIFT
  sed -n '/^  func addErrorNotification()/,/^  var currentPhotoOutput:/{ /^  var currentPhotoOutput:/!p; }' "$camera/Current/CameraSessionManager.swift"
  echo '}'
} > "$probe/Services.swift"

sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-ios14.0 -typecheck \
  "$probe/Services.swift" "$probe/helpers.swift" "$camera/Common/DeviceDiscovery.swift" "$metrics/Network/NetworkPath.swift"
cat "$probe/helpers.swift" > "$probe/main.swift"
cat >> "$probe/main.swift" <<'SWIFT'
let sample = Date(timeIntervalSince1970: 1672531200.125)
for fractional in [true, false, true] {
  let stamp = sample.legacyMetricTimestamp(fractional: fractional)
  precondition(stamp == (fractional ? "2023-01-01T00:00:00.125Z" : "2023-01-01T00:00:00Z"))
  precondition(stamp == sample.relayTimestamp(fractional: fractional))
  let expected = fractional ? sample : Date(timeIntervalSince1970: 1672531200)
  precondition(Date.legacyMetricDate(from: stamp) == expected)
  precondition(Date.relayMetricDate(from: stamp) == expected)
  precondition(nsFromISOString(stamp) == (fractional ? 1672531200125000000 : 1672531200000000000))
}
precondition(Date.legacyMetricDate(from: "2023-01-01T08:00:00.125+08:00") == sample)
precondition(Date.relayMetricDate(from: "invalid") == nil)
precondition(["session.id", "event.name", "expo.log.display_name"].allSatisfy(isReservedAttribute))
precondition(!["session.id2", "custom", "expo.", "expo"].contains(where: isReservedAttribute))
private let flag = AudioEnabledFlag()
DispatchQueue.concurrentPerform(iterations: 10001) { _ in flag.withLock { $0.toggle() } }
precondition(!flag.withLock { $0 })
print("Service checks passed: timestamp precision, reserved fields and 10001 concurrent flag toggles")
SWIFT
xcrun swift -swift-version 5 "$probe/main.swift"

# Match ExpoObserve's Swift 6 setting and the real EventEmitter transfer.
# Build object code so Swift's region isolation diagnostics actually run.
observe="$probe/expo-observe/ios/ObserveModule.swift"
{
  sed -n '/^import Foundation$/,$p' "$observe"
  cat <<'SWIFT'
struct Config { var integrations: [String: Any]? }
final class ObserveFixture {
  var lastIntegrations: [String: Any] = [:]
  var events: [[String: Any]] = []
  var warnings = 0
  var observeLogger: ObserveFixture { self }
  func warn(_ message: String) { warnings += 1 }
  func emit<P>(event: String, payload: sending P) {
    precondition(event == "configure")
    let message = payload as! [String: [String: Any]]
    events.append(message["integrations"]!)
  }
  func configure(_ config: Config) {
SWIFT
  sed -n '/^      self.lastIntegrations = config.integrations/,/^    }$/p' "$observe"
  cat <<'SWIFT'
}
let fixture = ObserveFixture()
let filters = NSMutableArray(array: ["session"])
let navigation = NSMutableDictionary(dictionary: ["filteredParams": filters])
fixture.configure(Config(integrations: ["expo-router": navigation, "react-navigation": true]))
precondition(fixture.lastIntegrations["react-navigation"] as? Bool == true)
filters.add("user")
navigation["enabled"] = false
fixture.configure(Config(integrations: nil))
precondition(fixture.lastIntegrations.isEmpty && fixture.events.count == 2)
let original = fixture.events[0]["expo-router"] as! [String: Any]
precondition(original["filteredParams"] as? [String] == ["session"] && original["enabled"] == nil)
precondition(fixture.events[0]["react-navigation"] as? Bool == true)
precondition(fixture.events[1].isEmpty && fixture.warnings == 0)
fixture.configure(Config(integrations: ["unsupported": Date()]))
precondition(fixture.events.count == 2 && fixture.warnings == 1)
print("Swift 6 Observe checks passed: isolated payload, retained config, reset and invalid input")
SWIFT
} > "$probe/Observe.swift"
xcrun --sdk iphoneos swiftc -swift-version 6 -sdk "$sdk" -target arm64-apple-ios14.0 \
  -c "$probe/Observe.swift" -o "$probe/Observe.o"
xcrun swift -swift-version 6 "$probe/Observe.swift"

# Compile without Swift Regex for the phone. Compare against the original
# matcher on the Mac where it is available.
jsi=compat/ios14/RelayJSICompatibility.swift
xcrun --sdk iphoneos swiftc -swift-version 6 -sdk "$sdk" -target arm64-apple-ios14.0 \
  -c "$jsi" -o "$probe/JSI.o"
cat "$jsi" > "$probe/Lock.swift"
cat >> "$probe/Lock.swift" <<'SWIFT'
func testJSI() {
  let count = RelayJSILock(initialState: 0)
  DispatchQueue.concurrentPerform(iterations: 10000) { _ in
    count.withLock { $0 += 1 }
  }
  precondition(count.withLock { $0 } == 10000)
  let wake = RelayJSILock(initialState: false)
  wake.withLock { $0 = true }
  precondition(wake.withLock { $0 })
  let pending = RelayJSILock<[() -> Int]>(uncheckedState: [])
  for n in 0..<8 { pending.withLockUnchecked { $0.append { n } } }
  let batch = pending.withLockUnchecked { callbacks in
    defer { callbacks.removeAll() }
    return callbacks
  }
  precondition(batch.map { $0() } == Array(0..<8))
  precondition(pending.withLockUnchecked { $0.isEmpty })
  var candidates = ["", "A1", "_", "$Name", "中文", "a\u{301}", "a\n", "0b", "a b", "💬"]
  for i in 0..<128 {
    let c = String(UnicodeScalar(i)!)
    candidates.append(contentsOf: [c, c + "x", "x" + c])
  }
  for name in candidates {
    let expected = name.wholeMatch(of: /^[a-zA-Z_$][a-zA-Z0-9_$]*$/) != nil
    precondition(relayJSIIdentifier(name) == expected)
  }
  print("JSI checks passed: 10000 increments, wake, callback order and \(candidates.count) identifiers")
}
testJSI()
SWIFT
xcrun swift -swift-version 6 "$probe/Lock.swift"
