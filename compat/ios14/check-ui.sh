#!/usr/bin/env bash
# Compile the Expo UI adapter with Apple's SDK before the full React Native build.
set -euo pipefail
probe="$(mktemp -d)"
xcrun --sdk iphoneos clang++ -target arm64-apple-ios14.0 -std=c++20 -fobjc-arc -fmodules \
  -Werror=unguarded-availability-new -fsyntax-only compat/ios14/RelaySheet.mm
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
  echo 'public enum ViewModifierRegistry {'
  echo '  public static var widgetKit: WidgetKitModifiers?'
  echo '  public static func register<M: ViewModifier>(_ name: String, builder: @escaping (Dict, AppContext, EventDispatcher) throws -> M) {}'
  echo '}'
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
"${swift[@]}" -I "$probe" -module-name ExpoUI -whole-module-optimization \
  -emit-module -emit-module-path "$probe/ExpoUI.swiftmodule" "${sources[@]}"

# Exercise WidgetKit and ActivityKit at their actual system versions. Only the
# JS renderer and module DSL need the full React Native application to link.
widgets="$probe/widgets/ios"
{
  echo 'import Foundation'
  sed -n '/^let pushNotificationsEnabledKey/,/^public final class WidgetsModule/{ /^public final class/d; p; }' "$widgets/WidgetsModule.swift"
  cat <<'SWIFT'
import SwiftUI
struct WidgetsDynamicView: View {
  init(name: String, kind: WidgetsKind, node: [String: Any], entryIndex: Int? = nil, environmentString: String? = nil) {}
  var body: some View { EmptyView() }
}
SWIFT
} > "$probe/WidgetBridge.swift"
{ echo 'import Foundation'; cat "$widgets"/Widgets{Storage,Events}.swift; } > "$probe/WidgetStorage.swift"
"${swift[@]}" -I "$probe" -module-name ExpoWidgets -typecheck -whole-module-optimization \
  "$probe/WidgetBridge.swift" "$widgets"/{LiveActivity,LiveActivityFactory,WidgetObject,WidgetsRecords,WidgetsContext,WidgetsExceptions}.swift \
  "$widgets"/Widgets/{AppIntent,EntryView,TimelineEntry,TimelineProvider,Type,Utils,WidgetsJSRuntime,WidgetsLayoutRegistry,WidgetModifiers}.swift \
  "$widgets"/Widgets/{Buttons,RedBoxView,WidgetLiveActivity,LiveActivityBanner}.swift \
  "$probe/WidgetStorage.swift"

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
