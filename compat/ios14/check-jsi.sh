#!/usr/bin/env bash
# Check all Swift <-> C++ call sites with the actual React Native headers,
# before paying the cost of building React and the Hermes engine.
set -euo pipefail
probe="$(mktemp -d)"
fetch() {
  local name="$1" version="$2" digest
  mkdir "$probe/$name"
  digest="$(awk -v spec="$name@$version:" '$1 == spec && NF == 1 {getline; sub(/}$/, "", $3); print $3; exit}' pnpm-lock.yaml)"
  curl -fsSL --retry 3 "https://registry.npmjs.org/$name/-/$name-$version.tgz" -o "$probe/$name.tgz"
  test "sha512-$(openssl dgst -sha512 -binary "$probe/$name.tgz" | openssl base64 -A)" = "$digest"
  tar -xzf "$probe/$name.tgz" --strip-components=1 -C "$probe/$name"
}
fetch expo-modules-jsi 58.0.23
fetch react-native 0.88.1
python3 -B compat/ios14/expo-jsi.py "$probe/expo-modules-jsi" --swift-6-2
apple="$probe/expo-modules-jsi/apple"
rn="$probe/react-native/ReactCommon"
headers="$apple/Sources/ExpoModulesJSI-Cxx/include"
PODS_ROOT="$probe" RN_ROOT="$probe/react-native" bash "$apple/scripts/generate-modulemap.sh"
echo "module ExpoModulesJSI_Cxx { umbrella \"$headers\" export * }" > "$probe/module.modulemap"
find "$apple/Sources/ExpoModulesJSI" -name '*.swift' > "$probe/sources"
xcrun --sdk iphoneos swiftc -target arm64-apple-ios14.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -module-name ExpoModulesJSI -parse-as-library -swift-version 6 -cxx-interoperability-mode=default \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  -Xfrontend -clang-header-expose-decls=has-expose-attr -enable-library-evolution \
  -Xcc -std=c++20 -Xcc "-fmodule-map-file=$apple/.generated/module.modulemap" \
  -Xcc "-fmodule-map-file=$probe/module.modulemap" -Xcc "-I$headers/Public" \
  -Xcc "-I$rn" -Xcc "-I$rn/jsi" -Xcc -iapinotes-modules -Xcc "$apple/APINotes" \
  -whole-module-optimization -c "@$probe/sources" -o "$probe/JSI.o"
test -s "$probe/JSI.o"
echo "Compiled the Expo JSI Swift bridge with React Native headers for arm64 iOS 14"
