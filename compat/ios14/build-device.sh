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
  ProbeExpo*|ProbeEX*|ProbeRN*) scheme="$1" ;;
  *) exit 2 ;;
esac
# Capture xcodebuild's own status and complete output before formatting it.
# A closed log reader must never break the build or shadow a compiler error.
log="$RUNNER_TEMP/$1.log"
status=0
xcodebuild -workspace "$app.xcworkspace" -scheme "$scheme" \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$RUNNER_TEMP/Derived" -jobs 4 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= \
  IPHONEOS_DEPLOYMENT_TARGET=14.0 COMPILER_INDEX_STORE_ENABLE=NO \
  build > "$log" 2>&1 || status=$?
LC_ALL=C grep -E 'error:|BUILD (FAILED|SUCCEEDED)|^Libtool .*/lib(T3[[:alnum:]]+|ExpoVideo)[.]a ' "$log" || true
if [[ "$status" != 0 ]]; then tail -n 15 "$log" || true; fi
if [[ "$status" == 0 && "$1" == modules ]]; then
  while read -r name; do
    archive="$RUNNER_TEMP/Derived/Build/Products/Release-iphoneos/$name/lib$name.a"
    [[ -s "$archive" ]] || { echo "Missing device library $name"; exit 1; }
    echo "Device library built: $name"
  done < "$RUNNER_TEMP/native-targets.txt"
fi
exit "$status"
