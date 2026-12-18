import { use, type ReactNode } from "react";
import { Platform, View } from "react-native";
import {
  SafeAreaInsetsContext,
  SafeAreaView,
  type EdgeInsets,
} from "react-native-safe-area-context";

import { ScreenScrollViewManualBottomInset } from "../../../components/ui/ScreenScrollView";
import {
  NativeColumnLayoutMetricsContext,
  useNativeLayoutMetrics,
} from "../../../native/native-layout-metrics";
import type { WorkspaceSearchTab } from "./workspace-tabs-state";

const IOS_TAB_BAR_HEIGHT = 49;

export function WorkspaceTabBody(props: {
  readonly tab: WorkspaceSearchTab;
  readonly insets: EdgeInsets;
  readonly children: ReactNode;
}) {
  const column = use(NativeColumnLayoutMetricsContext);
  const root = useNativeLayoutMetrics();
  if (
    Platform.OS !== "ios" ||
    Number.parseInt(String(Platform.Version), 10) !== 14 ||
    props.tab === "threads"
  ) {
    return <SafeAreaInsetsContext value={props.insets}>{props.children}</SafeAreaInsetsContext>;
  }

  // On iOS 14, non-initial tabs inside RNSTabBarController lose UIWindow's safeAreaInsets
  // ([statusBarTop, 0, homeIndicatorBottom, 0]) in their nested SafeAreaProvider and
  // T3LayoutMetricsView, reporting only the bar height (44 or 96 with search bar) and 0 bottom.
  const rootTop = root?.safeArea.top ?? 0;
  const rootBottom = root?.safeArea.bottom ?? 0;
  const colTop = column?.safeArea.top ?? props.insets.top;
  const colBottom = column?.safeArea.bottom ?? props.insets.bottom;
  const missingWindowInsets =
    rootTop > 0 &&
    (rootBottom > 0
      ? colBottom < rootBottom || props.insets.top < rootTop + 44
      : colTop > 0 && colTop <= (props.tab === "settings" ? 96 : 44));
  const extraTop = missingWindowInsets ? rootTop : 0;
  const effectiveBottom = missingWindowInsets
    ? Math.max(colBottom, rootBottom + IOS_TAB_BAR_HEIGHT)
    : colBottom;

  // The native provider already places these tabs below the header. As in the PR list,
  // prevent UIKit from moving the scroll offset again when a search field attaches.
  const manualBottom = props.tab === "usage" || props.tab === "settings" ? effectiveBottom : null;
  return (
    <SafeAreaView style={{ flex: 1 }} edges={["top"]}>
      <View style={extraTop > 0 ? { flex: 1, paddingTop: extraTop } : { flex: 1 }}>
        <SafeAreaInsetsContext value={{ ...props.insets, top: 0 }}>
          <NativeColumnLayoutMetricsContext
            value={
              column && {
                ...column,
                safeArea: { ...column.safeArea, top: 0, bottom: effectiveBottom },
              }
            }
          >
            <ScreenScrollViewManualBottomInset value={manualBottom}>
              {props.children}
            </ScreenScrollViewManualBottomInset>
          </NativeColumnLayoutMetricsContext>
        </SafeAreaInsetsContext>
      </View>
    </SafeAreaView>
  );
}
