#!/usr/bin/env bash
# Run inside the generated iOS directory. Keep build products reusable between
# the module and app schemes, including Hermes and the Expo core dependencies.
set -euo pipefail
projects=(*.xcodeproj)
app="${projects[0]%.xcodeproj}"
test -d "$app.xcworkspace"
case "${1:?expected modules or app}" in
  modules) scheme=RelayNativeChecks ;;
  app) scheme="$app" ;;
  *) exit 2 ;;
esac
xcodebuild -workspace "$app.xcworkspace" -scheme "$scheme" \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUNNER_TEMP/Derived" -jobs 4 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= \
  IPHONEOS_DEPLOYMENT_TARGET=14.0 COMPILER_INDEX_STORE_ENABLE=NO \
  build 2>&1 | tee -a "$RUNNER_TEMP/build.log" | \
  awk '/error:|fatal error:|BUILD (FAILED|SUCCEEDED)|^=== BUILD TARGET|Built target hermes(vm|c)$|^Libtool .*\/(T3[^/]+|ExpoVideo)\/lib/ {print; fflush()}'
