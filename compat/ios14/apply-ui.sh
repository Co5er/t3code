#!/usr/bin/env bash
# Only called in the disposable Actions checkout or the isolated SDK fixture.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)"
package="$(cd "$1" && pwd -P)"
widgets="$(cd "$2" && pwd -P)"
python3 - "$package" "$widgets" <<'PY'
import json, sys
from pathlib import Path

for name, root in zip(('@expo/ui', 'expo-widgets'), map(Path, sys.argv[1:])):
    package = json.loads((root / 'package.json').read_text())
    if (package['name'], package['version']) != (name, '58.0.29'):
        raise ValueError(f'Review {name} before applying the compatibility patch')
if any((Path(sys.argv[1]) / 'ios').glob('Relay*.swift')):
    raise ValueError('Already adapted Expo UI')
PY
# Apply strictly to the installed source. All changes are checked before
# anything is written. Git replaces the files instead of editing pnpm links.
apply_patch_file() (
  cd "$1"
  GIT_CEILING_DIRECTORIES="$(dirname "$1")" git apply --no-index --whitespace=error "${@:2}"
)
apply_patch_file "$package" --check "$here/expo-ui.patch"
apply_patch_file "$widgets" --check "$here/expo-widgets.patch"
apply_patch_file "$package" "$here/expo-ui.patch"
apply_patch_file "$widgets" "$here/expo-widgets.patch"
grep -q 'relayDimensions(' "$package/ios/UIBaseView.swift"
grep -q '#available(iOS 16.2' "$widgets/ios/LiveActivityFactory.swift"
cp "$here"/swiftui/Relay*.swift "$package/ios/"
