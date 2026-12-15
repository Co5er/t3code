#!/usr/bin/env bash
# Fast iPhone SDK availability probe. The app target always compiles against real Expo.
set -euo pipefail
terminal=apps/mobile/modules/t3-terminal/ios
preview=apps/mobile/modules/t3-preview-tunnel/ios
headers=apps/mobile/modules/t3-terminal/Vendor/libghostty/GhosttyKit.xcframework/ios-arm64/Headers
probe="$(mktemp -d)"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
swift=(xcrun --sdk iphoneos swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-ios14.0)
# Supply just the Expo view base and event sink, never a UIKit or Ghostty substitute.
cat > "$probe/ExpoProbe.swift" <<'SWIFT'
import UIKit
public final class AppContext {}
open class ExpoView: UIView {
  public required init(appContext: AppContext? = nil) { super.init(frame: .zero) }
  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError() }
}
public struct EventDispatcher {
  public init() {}
  public func callAsFunction(_ payload: [String: Any] = [:]) {}
}
SWIFT
"${swift[@]}" -emit-module -module-name ExpoModulesCore "$probe/ExpoProbe.swift" \
  -emit-module-path "$probe/ExpoModulesCore.swiftmodule"
# Test the production access coordinator without the Expo module DSL.
{ echo 'import Foundation'; sed -n '/^final class T3TunnelAccess/,$p' "$preview/T3PreviewTunnelModule.swift"; } > "$probe/Access.swift"
status=0
"${swift[@]}" -typecheck -I "$probe" -I "$headers" "$terminal/T3TerminalView.swift" \
  "$terminal/TerminalOutputBuffer.swift" "$terminal/TerminalTextSelectionViewController.swift" || status=1
"${swift[@]}" -typecheck -I "$probe" "$probe/Access.swift" "$preview/T3TunnelWebView.swift" \
  "$preview/T3SocksListener.swift" "$preview/T3PreviewSession.swift" "$preview/T3Loopback.swift" || status=1
exit "$status"
