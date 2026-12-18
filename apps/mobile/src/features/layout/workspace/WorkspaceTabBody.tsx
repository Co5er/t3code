import { use, type ReactNode } from "react";
import { Platform } from "react-native";
import {
  SafeAreaInsetsContext,
  SafeAreaView,
  type EdgeInsets,
} from "react-native-safe-area-context";

import { ScreenScrollViewManualBottomInset } from "../../../components/ui/ScreenScrollView";
import { NativeColumnLayoutMetricsContext } from "../../../native/native-layout-metrics";
import type { WorkspaceSearchTab } from "./workspace-tabs-state";

export function WorkspaceTabBody(props: {
  readonly tab: WorkspaceSearchTab;
  readonly insets: EdgeInsets;
  readonly children: ReactNode;
}) {
  const column = use(NativeColumnLayoutMetricsContext);
  if (
    Platform.OS !== "ios" ||
    Number.parseInt(String(Platform.Version), 10) !== 14 ||
    props.tab === "threads"
  ) {
    return <SafeAreaInsetsContext value={props.insets}>{props.children}</SafeAreaInsetsContext>;
  }

  // The native provider already places these tabs below the header. As in the PR list,
  // prevent UIKit from moving the scroll offset again when a search field attaches.
  const manualBottom =
    props.tab === "usage" || props.tab === "settings"
      ? (column?.safeArea.bottom ?? props.insets.bottom)
      : null;
  return (
    <SafeAreaView style={{ flex: 1 }} edges={["top"]}>
      <SafeAreaInsetsContext value={{ ...props.insets, top: 0 }}>
        <NativeColumnLayoutMetricsContext
          value={column && { ...column, safeArea: { ...column.safeArea, top: 0 } }}
        >
          <ScreenScrollViewManualBottomInset value={manualBottom}>
            {props.children}
          </ScreenScrollViewManualBottomInset>
        </NativeColumnLayoutMetricsContext>
      </SafeAreaInsetsContext>
    </SafeAreaView>
  );
}
