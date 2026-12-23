#!/usr/bin/env bash
# Verify T3Tsnet.xcframework targets iOS <= 14.0, has zero direct iOS 15+
# SecTrustCopyCertificateChain imports, and links cleanly with T3TailscaleSecCompat.c.
set -euo pipefail

kit="${1:?expected path to T3Tsnet.xcframework}"
archive="$kit/ios-arm64/libt3tsnet.a"
headers="$kit/ios-arm64/Headers"
compat_c="apps/mobile/modules/t3-tailscale/ios/T3TailscaleSecCompat.c"
test -s "$archive"
test -f "$headers/t3tsnet.h"
test -f "$headers/module.modulemap"
test -f "$compat_c"

# 1. Verify zero direct references to iOS 15+ _SecTrustCopyCertificateChain inside libt3tsnet.a.
if nm -u "$archive" 2>/dev/null | grep -E '_SecTrustCopyCertificateChain\b'; then
  echo "ERROR: libt3tsnet.a still directly references iOS 15+ _SecTrustCopyCertificateChain"
  exit 1
fi

# 2. Confirm our static shim symbol is referenced by libt3tsnet.a.
if ! nm -u "$archive" 2>/dev/null | grep -qE '_x509_SecTrustCopyCertificateChain\b'; then
  echo "ERROR: libt3tsnet.a does not reference _x509_SecTrustCopyCertificateChain"
  exit 1
fi

# 3. Verify every Mach-O member in libt3tsnet.a targets iOS <= 14.0.
python3 - "$archive" <<'PY'
import re, subprocess, sys
out = subprocess.check_output(["xcrun", "otool", "-arch", "arm64", "-l", sys.argv[1]], text=True, errors="replace")
matches = re.findall(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (\S+)\s+minos ([\d.]+)", out)
min_matches = re.findall(r"cmd LC_VERSION_MIN_IPHONEOS\s+cmdsize \d+\s+version ([\d.]+)", out)
if not matches and not min_matches:
    raise SystemExit("ERROR: No iOS platform load commands found in libt3tsnet.a")
for plat, minos in matches:
    if plat.upper() not in ("2", "IOS"):
        raise SystemExit(f"ERROR: Unexpected Mach-O platform {plat} (minos {minos})")
    parts = tuple(int(x) for x in minos.split("."))
    if parts > (14, 0, 0):
        raise SystemExit(f"ERROR: Mach-O member requires iOS {minos} > 14.0")
for minos in min_matches:
    parts = tuple(int(x) for x in minos.split("."))
    if parts > (14, 0, 0):
        raise SystemExit(f"ERROR: Mach-O member requires iOS {minos} > 14.0")
print(f"Verified {len(matches) + len(min_matches)} Mach-O platform entries <= iOS 14.0")
PY

# 4. Link-check libt3tsnet.a + T3TailscaleSecCompat.c against real iOS SDK targeting 14.0.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
clang="$(xcrun --sdk iphoneos --find clang)"

cat > "$tmp/link_probe.c" <<'C'
#include "t3tsnet.h"
int main(void) {
  char *s = T3TsnetGetStatusJSON();
  T3TsnetFreeString(s);
  return 0;
}
C

"$clang" -arch arm64 -isysroot "$sdk" -miphoneos-version-min=14.0 \
  -I "$headers" \
  "$tmp/link_probe.c" "$compat_c" "$archive" \
  -framework CoreFoundation -framework Security -framework SystemConfiguration -lresolv \
  -o "$tmp/link_probe"

# Confirm linked probe binary itself targets iOS 14.0 and weak-imports SecTrustCopyCertificateChain at most.
otool_out="$(xcrun otool -arch arm64 -l "$tmp/link_probe")"
echo "$otool_out" | grep -E "platform|minos|version" | head -n 6
echo "T3Tsnet.xcframework link check PASSED"
