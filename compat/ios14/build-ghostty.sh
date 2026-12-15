#!/usr/bin/env bash
# Run in a disposable macOS checkout. Only write rebuilt libraries into the CI staging directory.
set -euo pipefail

source_dir="$RUNNER_TEMP/ghostty-src"
zig_dir="$RUNNER_TEMP/zig-0.16.0"
revision="$(python3 compat/ios14/ghostty.py revision)"
grep -Fq "$revision" apps/mobile/modules/t3-terminal/THIRD_PARTY_NOTICES.md
git init -q "$source_dir"
git -C "$source_dir" fetch --depth=1 --no-tags https://github.com/Yash-Singh1/ghostty.git "$revision"
git -C "$source_dir" checkout -q --detach FETCH_HEAD
python3 compat/ios14/ghostty.py retarget "$source_dir"

case "$(uname -m)" in
  x86_64) arch=x86_64; digest=0387557ed1877bc6a2e1802c8391953baddba76081876301c522f52977b52ba7 ;;
  arm64) arch=aarch64; digest=b23d70deaa879b5c2d486ed3316f7eaa53e84acf6fc9cc747de152450d401489 ;;
  *) exit 2 ;;
esac
mkdir -p "$zig_dir"
curl -fsSL --retry 3 "https://ziglang.org/download/0.16.0/zig-${arch}-macos-0.16.0.tar.xz" -o "$zig_dir/zig.tar.xz"
(cd "$zig_dir" && echo "$digest  zig.tar.xz" | shasum -a 256 --check && tar -xJf zig.tar.xz --strip-components=1)
test "$("$zig_dir/zig" version)" = "0.16.0"
if ! xcrun metal --version; then
  xcodebuild -downloadComponent MetalToolchain
  xcrun metal --version
fi

# Use the upstream T3 build recipe in a temporary module so it cannot overwrite
# the reference archives. Its universal target now contains just the iOS pair.
staging="$RUNNER_TEMP/terminal"
mkdir -p "$staging/scripts"
cp apps/mobile/modules/t3-terminal/scripts/build-libghostty-ios16.sh "$staging/scripts/"
cp -R apps/mobile/modules/t3-terminal/Vendor "$staging/"
GHOSTTY_ZIG="$zig_dir/zig" GHOSTTY_SOURCE_DIR="$source_dir" bash "$staging/scripts/build-libghostty-ios16.sh"
cp -R "$staging/Vendor/libghostty/GhosttyKit.xcframework" "$RUNNER_TEMP/ghostty-ios14"
python3 compat/ios14/ghostty.py verify "$RUNNER_TEMP/ghostty-ios14"
