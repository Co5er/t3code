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
link_slice() {
  local sdk="$1" suffix="$2" headers="$kit/ios-arm64$2/Headers"
  local executable="$RUNNER_TEMP/terminal-link-$sdk"
  # The independent Swift API check imports the headers in the T3 checkout.
  local reference="apps/mobile/modules/t3-terminal/Vendor/libghostty/GhosttyKit.xcframework"
  for file in ghostty.h module.modulemap; do
    cmp "$reference/ios-arm64$suffix/Headers/$file" "$headers/$file"
  done
  xcrun --sdk "$sdk" clang -target "arm64-apple-ios14.0$suffix" \
    -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
    -I"$headers" "$RUNNER_TEMP/terminal-link.c" "$kit/ios-arm64$suffix/libghostty-fat.a" \
    -Wl,-u,_ghostty_surface_feed_data -Wl,-u,_ghostty_surface_new -Wl,-u,_ghostty_surface_set_size \
    -framework CoreText -framework CoreGraphics -framework CoreFoundation -framework QuartzCore \
    -framework Foundation -framework IOSurface -framework Metal -framework MetalKit -framework UIKit \
    -lc++ -lz -o "$executable"
  xcrun vtool -show-build "$executable" | tee "$executable.version"
  grep -Eq 'minos[[:space:]]+14\.0(\.0)?$' "$executable.version"
}
link_slice iphoneos ""
link_slice iphonesimulator "-simulator"
