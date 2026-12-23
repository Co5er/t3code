#!/usr/bin/env bash
# Fast iPhone SDK availability probe. The app target always compiles against real Expo.
set -euo pipefail
terminal=apps/mobile/modules/t3-terminal/ios
tailscale=apps/mobile/modules/t3-tailscale/ios
tailscale_headers=apps/mobile/modules/t3-tailscale/Vendor/libt3tsnet/Headers
preview=apps/mobile/modules/t3-preview-tunnel/ios
controls=apps/mobile/modules/t3-native-controls/ios
composer=apps/mobile/modules/t3-composer-editor/ios
diff=apps/mobile/modules/t3-review-diff/ios
headers=apps/mobile/modules/t3-terminal/Vendor/libghostty/GhosttyKit.xcframework/ios-arm64/Headers
probe="$(mktemp -d)"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
swift=(xcrun --sdk iphoneos swiftc -swift-version 5 -sdk "$sdk" -target arm64-apple-ios14.0)
# Supply just the Expo view base and event sink, never a UIKit or Ghostty substitute.
cat > "$probe/ExpoProbe.swift" <<'SWIFT'
@_exported import UIKit
public protocol Record {}
public protocol Enumerable {}
@propertyWrapper public struct Field<Value> {
  public var wrappedValue: Value
  public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
public final class AppContext {}
public protocol ExpoAppDelegateSubscriber: AnyObject {}
public struct Promise {
  public func resolve(_ value: Any?) {}
}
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
"${swift[@]}" -typecheck -I "$probe" -I "$tailscale_headers" \
  -import-objc-header "$tailscale/T3TailscaleBridge.h" \
  "$tailscale/T3TailscaleCoordinator.swift" \
  "$tailscale/T3TailscaleURLProtocol.swift" \
  "$tailscale/T3TailscaleAppDelegateSubscriber.swift" || status=1
"${swift[@]}" -typecheck -I "$probe" "$probe/Access.swift" "$preview/T3TunnelWebView.swift" \
  "$preview/T3SocksListener.swift" "$preview/T3PreviewSession.swift" "$preview/T3Loopback.swift" || status=1
if [[ "${1:-}" == "--controls" ]]; then
  sed '/^@ExpoModule/,$d' "$composer/T3ComposerEditorModule.swift" > "$probe/Clipboard.swift"
  "${swift[@]}" -typecheck -I "$probe" "$probe/Clipboard.swift" "$composer/T3ComposerEditorView.swift" || status=1
  "${swift[@]}" -typecheck -I "$probe" "$diff/ReviewDiffCodeLayout.swift" "$diff/T3ReviewDiffView.swift" || status=1
  sed -n '1,2p; /^public final class T3KeyboardCommandsView/,$p' \
    "$controls/T3KeyboardCommandsModule.swift" > "$probe/Keyboard.swift"
  views=("$probe/Keyboard.swift")
  for source in "$controls"/*.swift; do
    case "$source" in
      */T3NativeControlsModule.swift|*/T3KeyboardCommandsModule.swift) continue ;;
    esac
    views+=("$source")
  done
  "${swift[@]}" -typecheck -whole-module-optimization -I "$probe" "${views[@]}" || status=1
  for spec in expo-symbols@58.0.5 expo-sharing@58.0.23; do
    name="${spec%@*}"
    version="${spec#*@}"
    mkdir "$probe/$name"
    digest="$(awk -v spec="$spec:" '$1 == spec && NF == 1 {getline; sub(/}$/, "", $3); print $3; exit}' pnpm-lock.yaml)"
    curl -fsSL --retry 3 "https://registry.npmjs.org/$name/-/$name-$version.tgz" -o "$probe/$name.tgz"
    test "sha512-$(openssl dgst -sha512 -binary "$probe/$name.tgz" | openssl base64 -A)" = "$digest"
    tar -xzf "$probe/$name.tgz" --strip-components=1 -C "$probe/$name"
    python3 "compat/ios14/$name.py" "$probe/$name"
  done
  symbols="$probe/expo-symbols"
  "${swift[@]}" -typecheck -I "$probe" "$symbols/ios/SymbolRecords.swift" \
    "$symbols/ios/SymbolEffects.swift" "$symbols/ios/SymbolView.swift" || status=1
  sharing="$probe/expo-sharing/ios"
  {
    echo 'import ExpoModulesCore'
    sed -n '/^enum ExpoContentType:/,/^}$/p' "$sharing/SharingRecords.swift"
    echo 'struct FailedToFetchURLContentDetailsException: Error { init(_ details: (URL, String)) {} }'
  } > "$probe/Details.swift"
  "${swift[@]}" -typecheck -I "$probe" "$probe/Details.swift" "$sharing/ResolveUrlContentDetails.swift" || status=1
  cat compat/ios14/ShareHeaders.swift compat/ios14/check-sharing.swift > "$probe/Headers.swift"
  xcrun swiftc -swift-version 5 -parse-as-library "$probe/Headers.swift" -o "$probe/check-sharing"
  "$probe/check-sharing"
fi
exit "$status"
