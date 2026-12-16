#!/usr/bin/env bash
# Standalone smoke test for the legacy controls. No T3 server or account.
set -euo pipefail
work="$(mktemp -d)"
app="$work/RelaySmoke.app"
bundle="dev.co5er.relay14.smoke"
mkdir "$app"
python3 - "$app" "$bundle" <<'PY'
import plistlib, sys
from pathlib import Path
(Path(sys.argv[1]) / 'Info.plist').write_bytes(plistlib.dumps(dict(
    CFBundleIdentifier=sys.argv[2], CFBundleName='RelaySmoke', CFBundleExecutable='RelaySmoke',
    CFBundleVersion='1', CFBundleShortVersionString='1.0', CFBundlePackageType='APPL',
    UIDeviceFamily=[1], MinimumOSVersion='14.0', UILaunchScreen={}
)))
PY
cat > "$work/Bridge.h" <<'OBJC'
#import <UIKit/UIKit.h>
void exerciseRelaySheet(UIViewController * _Nonnull source, void (^ _Nonnull complete)(NSString * _Nonnull));
OBJC
target="$(uname -m)-apple-ios14.0-simulator"
for file in RelaySheet check-sheet; do
  xcrun --sdk iphonesimulator clang++ -target "$target" -std=c++20 -fobjc-arc -fmodules \
    -c "compat/ios14/$file.mm" -o "$work/$file.o"
done
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -target "$target" \
  -import-objc-header "$work/Bridge.h" "$work/RelaySheet.o" "$work/check-sheet.o" -lc++ \
  compat/ios14/SwiftUISmoke.swift compat/ios14/swiftui/Relay{Input,Usage}.swift -o "$app/RelaySmoke"
codesign --force --sign - "$app"
xcrun simctl list runtimes --json > "$work/runtimes.json"
runtime="$(python3 - "$work/runtimes.json" <<'PY'
import json, sys
items = [r for r in json.load(open(sys.argv[1]))['runtimes'] if r['isAvailable'] and r['name'].startswith('iOS ')]
print(max(items, key=lambda r: (r['version'].startswith('18.'), tuple(map(int, r['version'].split('.')))))['identifier'])
PY
)"
device="$(xcrun simctl create RelaySwiftUI com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro "$runtime")"
trap 'xcrun simctl shutdown "$device" || true; xcrun simctl delete "$device" || true' EXIT
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
result="$(xcrun simctl get_app_container "$device" "$bundle" data)/Documents/result"
for attempt in {1..50}; do
  if [[ -s "$result" ]]; then
    cat "$result"
    grep -q '^PASS ' "$result"
    exit 0
  fi
  sleep 2
done
xcrun simctl spawn "$device" log show --last 2m --style compact --predicate 'process == "RelaySmoke"' | tail -30
exit 1
