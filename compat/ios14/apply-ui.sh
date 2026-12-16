#!/usr/bin/env bash
# Only called in the disposable Actions checkout or the isolated SDK fixture.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)"
package="$(cd "$1" && pwd -P)"
python3 - "$package" <<'PY'
import json, sys
from pathlib import Path

root = Path(sys.argv[1])
package = json.loads((root / 'package.json').read_text())
if (package['name'], package['version']) != ('@expo/ui', '58.0.29'):
    raise ValueError('Review the pinned Expo UI release before applying the compatibility patch')
if any((root / 'ios').glob('Relay*.swift')):
    raise ValueError('Already adapted Expo UI')
PY
# Apply strictly to the installed source. All changes are checked before
# anything is written. Git replaces the files instead of editing pnpm links.
(cd "$package" && GIT_CEILING_DIRECTORIES="$(dirname "$package")" git apply --no-index --whitespace=error "$here/expo-ui.patch")
grep -q 'relayDimensions(' "$package/ios/UIBaseView.swift"
cp "$here"/swiftui/Relay*.swift "$package/ios/"
