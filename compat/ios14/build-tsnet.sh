#!/usr/bin/env bash
# Build official tailscale.com/tsnet as an iOS 14 arm64 XCFramework (T3Tsnet.xcframework).
# Run on macOS with Xcode iOS SDK and Go (GOTOOLCHAIN=auto switches to go.mod's version).
set -euo pipefail

repo_root="$(pwd)"
go_dir="$repo_root/apps/mobile/modules/t3-tailscale/go"
headers_dir="$repo_root/apps/mobile/modules/t3-tailscale/Vendor/libt3tsnet/Headers"
out_xcframework="${1:-$RUNNER_TEMP/t3tsnet-ios14}"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

export GOTOOLCHAIN=auto

cd "$go_dir"
go version

# Run Go unit tests on the host first before cross-compiling for iOS.
omitted_tags="ts_omit_aws,ts_omit_bird,ts_omit_dbus,ts_omit_drive,ts_omit_kube,ts_omit_logtail,ts_omit_qrcodes,ts_omit_relayserver,ts_omit_sdnotify,ts_omit_serve,ts_omit_ssh,ts_omit_synology,ts_omit_syslog,ts_omit_systray,ts_omit_taildrop,ts_omit_tap,ts_omit_tpm,ts_omit_wakeonlan,ts_omit_webclient,ts_omit_acme,ts_omit_appconnectors,ts_omit_advertiseexitnode,ts_omit_advertiseroutes,ts_omit_clientupdate,ts_omit_cloud,ts_omit_completion,ts_omit_desktop_sessions,ts_omit_doctor,ts_omit_flashappliance,ts_omit_hujsonconf,ts_omit_iptables,ts_omit_linuxdnsfight,ts_omit_networkmanager,ts_omit_posture,ts_omit_resolved"

CGO_ENABLED=0 go test -tags "$omitted_tags" .

# Go 1.27's crypto/x509/internal/macos imports SecTrustCopyCertificateChain (iOS 15+).
# Overlay that single cgo_import_dynamic directive to bind statically to our iOS 14 shim
# x509_SecTrustCopyCertificateChain in T3TailscaleSecCompat.c.
goroot="$(go env GOROOT)"
src_security="$goroot/src/crypto/x509/internal/macos/security.go"
test -f "$src_security"
patched_security="$work_dir/security.go"
python3 - "$src_security" "$patched_security" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
text = open(src, "r", encoding="utf-8").read()
needle = '//go:cgo_import_dynamic x509_SecTrustCopyCertificateChain SecTrustCopyCertificateChain "/System/Library/Frameworks/Security.framework/Versions/A/Security"'
replacement = '//go:cgo_import_static x509_SecTrustCopyCertificateChain'
if needle not in text:
    raise SystemExit(f"Expected directive not found in {src}")
open(dst, "w", encoding="utf-8").write(text.replace(needle, replacement, 1))
PY

overlay_json="$work_dir/overlay.json"
python3 - "$src_security" "$patched_security" "$overlay_json" <<'PY'
import json, sys
src, dst, out = sys.argv[1], sys.argv[2], sys.argv[3]
json.dump({"Replace": {src: dst}}, open(out, "w", encoding="utf-8"))
PY

sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
clang="$(xcrun --sdk iphoneos --find clang)"
cc_flags="-arch arm64 -isysroot $sdk -miphoneos-version-min=14.0"

mkdir -p "$work_dir/device"
GOOS=ios \
GOARCH=arm64 \
CGO_ENABLED=1 \
CC="$clang $cc_flags" \
CGO_CFLAGS="$cc_flags" \
CGO_LDFLAGS="$cc_flags" \
  go build \
    -buildmode=c-archive \
    -trimpath \
    -tags "$omitted_tags" \
    -overlay "$overlay_json" \
    -ldflags="-s -w" \
    -o "$work_dir/device/libt3tsnet.a" \
    .

test -s "$work_dir/device/libt3tsnet.a"

# Ensure the checked-in header matches our exported C ABI and package into an XCFramework.
rm -rf "$work_dir/T3Tsnet.xcframework" "$out_xcframework"
xcodebuild -create-xcframework \
  -library "$work_dir/device/libt3tsnet.a" \
  -headers "$headers_dir" \
  -output "$work_dir/T3Tsnet.xcframework"

mkdir -p "$(dirname "$out_xcframework")"
ditto "$work_dir/T3Tsnet.xcframework" "$out_xcframework"
ls -lh "$out_xcframework/ios-arm64/libt3tsnet.a"
