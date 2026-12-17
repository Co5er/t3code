import { use, type ReactNode } from "react";
import { Platform } from "react-native";
import {
  SafeAreaInsetsContext,
  SafeAreaView,
  type EdgeInsets,
} from "react-native-safe-area-context";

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

  // On iOS 14 a retained tab's scroll view can start under its bar, especially as a
  // search field attaches. Let the column's native provider lay out the viewport.
  // Both manual inset sources must then describe the space *inside* that viewport.
  return (
    <SafeAreaView style={{ flex: 1 }} edges={["top"]}>
      <SafeAreaInsetsContext value={{ ...props.insets, top: 0 }}>
        <NativeColumnLayoutMetricsContext
          value={column && { ...column, safeArea: { ...column.safeArea, top: 0 } }}
        >
          {props.children}
        </NativeColumnLayoutMetricsContext>
      </SafeAreaInsetsContext>
    </SafeAreaView>
  );
}
