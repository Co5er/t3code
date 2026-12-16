#!/usr/bin/env bash
# Compile the Expo UI adapter with Apple's SDK before the full React Native build.
set -euo pipefail
probe="$(mktemp -d)"
ios="$probe/package/ios"
fetch() {
  local name="$1" directory="$2" spec="$3" digest
  mkdir "$directory"
  digest="$(awk -v spec="$spec:" '$1 == spec && NF == 1 {getline; sub(/}$/, "", $3); print $3; exit}' pnpm-lock.yaml)"
  curl -fsSL --retry 3 "https://registry.npmjs.org/$name/-/${name##*/}-58.0.29.tgz" -o "$directory.tgz"
  test "sha512-$(openssl dgst -sha512 -binary "$directory.tgz" | openssl base64 -A)" = "$digest"
  tar -xzf "$directory.tgz" --strip-components=1 -C "$directory"
}
fetch @expo/ui "$probe/package" "'@expo/ui@58.0.29'"
fetch expo-widgets "$probe/widgets" "expo-widgets@58.0.29"
patch="$PWD/patches/expo-widgets@58.0.29.patch"
(cd "$probe/widgets" && git apply --no-index --include='ios/*' "$patch")
bash compat/ios14/apply-ui.sh "$probe/package" "$probe/widgets"

swift=(xcrun --sdk iphoneos swiftc -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -target arm64-apple-ios14.0 -swift-version 5)
find "$ios" "$probe/widgets/ios" -name '*.swift' -print0 | xargs -0 "${swift[@]}" -parse
"${swift[@]}" -emit-module -module-name ExpoModulesCore compat/ios14/ExpoUIFixture.swift \
  -emit-module-path "$probe/ExpoModulesCore.swiftmodule"
{
  echo 'import ExpoModulesCore'
  echo 'enum ViewModifierRegistry { static var widgetKit: WidgetKitModifiers? }'
  sed -n '/^internal enum VerticalEdgeOptions:/,/^}/p' "$ios/Modifiers/ViewModifierRegistry.swift"
} > "$probe/Registry.swift"

sources=(
  "$probe/Registry.swift" "$ios"/Relay*.swift "$ios"/SlotView.swift
  "$ios"/{UniversalLayout,HStackView,VStackView,ChartView,DatePickerView,TextFieldView,SecureFieldView}.swift
  "$ios"/{NavigationLinkView,NavigationSplitViewView,NavigationStackView}.swift
  "$ios"/{Alert,Button,ConfirmationDialog}/*.swift
  "$ios"/Convertibles/{AxisOptions,EdgeOptions,VisibilityOptions,ScrollIndicatorVisibilityOptions,ShapeStyleValue,ToolbarItemPlacementOptions}.swift
  "$ios"/Modifiers/{ShapeTypes,NavigationModifiers,PresentationModifiers,WidgetKitModifiers}.swift
  "$ios"/Modifiers/{Background,ButtonBorderShape,ContentShape,ContainerShape,ContainerBackground,ControlSize,DynamicTypeSize,ForegroundStyle}Modifier.swift
  "$ios"/Modifiers/{KeyboardType,LabelStyle,MenuOrder,OnGeometryChange,OnSubmit,Refreshable,ScrollIndicators,Searchable,SubmitLabel,SwipeActions}Modifier.swift
  "$ios"/Modifiers/{TextContentType,TextInputAutocapitalization,ToggleStyle}Modifier.swift
)
"${swift[@]}" -I "$probe" -module-name ExpoUI -typecheck -whole-module-optimization "${sources[@]}"

# Run the production algorithms on the host without any mocked UIKit methods.
{
  echo 'import Foundation'
  echo 'struct ChartDataPoint { let xValue: String; let y: Double }'
  sed -n '/^struct RelayDay {/,/^}/p' "$ios/RelayUsage.swift"
  echo 'enum Conversion {'
  sed -n '/^  static func offsets(/,/^  }/p' "$ios/RelayInput.swift"
  sed -n '/^  static func length(/,/^  }/p' "$ios/RelayGeometry.swift"
  echo '}'
  cat <<'SWIFT'
let days = RelayDay.group([
  .init(xValue: "day2", y: 17), .init(xValue: "day3", y: 0),
  .init(xValue: "day2", y: 3), .init(xValue: "day3", y: .nan), .init(xValue: "day4", y: 4)
])
precondition(days.map(\.key) == ["day2", "day3", "day4"])
precondition(days.map(\.total) == [20, 0, 4])
precondition(days.first?.segments.map(\.y) == [17, 3])
let text = "中👩🏽‍💻e\u{301}文"
precondition(Conversion.offsets(in: text, start: 3, end: 1) == 1..<(text.utf16.count - 1))
precondition(Conversion.offsets(in: text, start: -1, end: 999) == 0..<text.utf16.count)
precondition(Conversion.length(0.5, of: 320) == 160)
precondition(Conversion.length(0, of: 320) == 0)
precondition(Conversion.length(0.5, of: 0) == nil)
precondition(Conversion.length(.infinity, of: 10) == nil)
print("Usage buckets, text selection and percentage sizing passed")
SWIFT
} > "$probe/logic.swift"
xcrun --sdk macosx swift "$probe/logic.swift"
