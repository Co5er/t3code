import { use, type ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vite-plus/test";
import { SafeAreaInsetsContext } from "react-native-safe-area-context";
import { NativeColumnLayoutMetricsContext } from "../../../native/native-layout-metrics";
import { WorkspaceTabBody } from "./WorkspaceTabBody";

const platform = vi.hoisted(() => ({ OS: "ios", Version: "14.7.1" }));
vi.mock("react-native", () => ({ Platform: platform }));
vi.mock("react-native-safe-area-context", async () => {
  const { createContext } = await import("react");
  return {
    SafeAreaInsetsContext: createContext(null),
    SafeAreaView: ({ edges, children }: { edges: string[]; children: ReactNode }) => (
      <main data-edges={edges.join(",")}>{children}</main>
    ),
  };
});
vi.mock("../../../native/native-layout-metrics", async () => {
  const { createContext } = await import("react");
  return { NativeColumnLayoutMetricsContext: createContext(null) };
});

function ListInsets() {
  const safe = use(SafeAreaInsetsContext)!;
  const column = use(NativeColumnLayoutMetricsContext);
  return (
    <span>
      {safe.top},{column?.safeArea.top ?? safe.top},{safe.bottom},{column?.safeArea.bottom}
    </span>
  );
}

it.each(["pullRequests", "issues", "usage", "settings", "workflows", "threads"] as const)(
  "places the top safe area exactly once for %s, including while a tab is warming up",
  (tab) => {
    for (const version of ["14.7.1", "18.0"]) {
      platform.Version = version;
      const insets = { top: tab === "settings" ? 140 : 88, bottom: 83, left: 0, right: 0 };
      const metrics = {
        width: 414,
        height: 896,
        horizontalSizeClass: "compact",
        verticalBarEdge: "none",
        safeArea: insets,
        reservedRegions: [],
      } as const;
      for (const column of [null, metrics]) {
        const html = renderToStaticMarkup(
          <NativeColumnLayoutMetricsContext value={column}>
            <WorkspaceTabBody tab={tab} insets={insets}>
              <ListInsets />
            </WorkspaceTabBody>
          </NativeColumnLayoutMetricsContext>,
        );
        const native = version === "14.7.1" && tab !== "threads";
        const top = native ? 0 : insets.top;
        expect(html.includes('data-edges="top"')).toBe(native);
        expect(html).toContain(`<span>${top},${top},83,${column ? 83 : ""}</span>`);
      }
    }
  },
);
