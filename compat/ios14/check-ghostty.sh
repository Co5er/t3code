#!/usr/bin/env bash
set -euo pipefail
kit="${1:?Path to the rebuilt GhosttyKit}"
python3 compat/ios14/ghostty.py verify "$kit"
# Link a real executable with T3's custom-I/O API, including the Metal backend.
cat > "$RUNNER_TEMP/terminal-link.c" <<'EOF'
#include "ghostty.h"
int main(int argc, char **argv) {
  return ghostty_init(argc, argv);
}
EOF
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
xcrun --sdk iphoneos clang -target arm64-apple-ios14.0 -isysroot "$sdk" \
  -I"$kit/ios-arm64/Headers" "$RUNNER_TEMP/terminal-link.c" "$kit/ios-arm64/libghostty-fat.a" \
  -Wl,-u,_ghostty_surface_feed_data -Wl,-u,_ghostty_surface_new -Wl,-u,_ghostty_surface_set_size \
  -framework CoreText -framework CoreGraphics -framework CoreFoundation -framework QuartzCore \
  -framework Foundation -framework IOSurface -framework Metal -framework MetalKit -framework UIKit \
  -lc++ -lz -o "$RUNNER_TEMP/terminal-link"
xcrun otool -l "$RUNNER_TEMP/terminal-link" | grep -A 5 LC_BUILD_VERSION
