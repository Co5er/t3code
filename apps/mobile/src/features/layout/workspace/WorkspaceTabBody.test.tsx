import { use, type ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { expect, it, vi } from "vite-plus/test";
import { SafeAreaInsetsContext } from "react-native-safe-area-context";
import { NativeColumnLayoutMetricsContext } from "../../../native/native-layout-metrics";
import {
  ScreenScrollView,
  ScreenScrollViewBottomInset,
} from "../../../components/ui/ScreenScrollView";
import { WorkspaceTabBody } from "./WorkspaceTabBody";

const platform = vi.hoisted(() => ({ OS: "ios", Version: "14.7.1" }));
const rootMetricsState = vi.hoisted(() => ({
  current: null as null | {
    readonly width: number;
    readonly height: number;
    readonly horizontalSizeClass: "compact";
    readonly verticalBarEdge: "none";
    readonly safeArea: { top: number; bottom: number; left: number; right: number };
    readonly reservedRegions: readonly [];
  },
}));
vi.mock("react-native", () => ({
  Platform: platform,
  View: ({ style, children }: { style?: { paddingTop?: number }; children?: ReactNode }) => (
    <section data-padding-top={style?.paddingTop ?? 0}>{children}</section>
  ),
}));
vi.mock("../../../native/NativeScrollViewMarker", () => ({
  NativeScrollView: (props: {
    contentInsetAdjustmentBehavior?: string;
    contentInset?: { top?: number; bottom?: number };
  }) => (
    <div>
      {props.contentInsetAdjustmentBehavior},{props.contentInset?.top ?? 0},
      {props.contentInset?.bottom ?? 0}
    </div>
  ),
}));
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
  return {
    NativeColumnLayoutMetricsContext: createContext(null),
    useNativeLayoutMetrics: () => rootMetricsState.current,
  };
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

it.each(["usage", "settings"] as const)(
  "keeps %s below its native header with one bottom clearance when UIKit changes the safe area",
  (tab) => {
    rootMetricsState.current = null;
    const insets = { top: 88, bottom: 0, left: 0, right: 0 };
    for (const top of [0, 88, 140, 88]) {
      const column = {
        width: 414,
        height: 896,
        horizontalSizeClass: "compact",
        verticalBarEdge: "none",
        safeArea: { ...insets, top, bottom: 83 },
        reservedRegions: [],
      } as const;
      const render = () =>
        renderToStaticMarkup(
          <NativeColumnLayoutMetricsContext value={column}>
            <WorkspaceTabBody tab={tab} insets={insets}>
              <ScreenScrollViewBottomInset value={tab === "usage" ? 80 : 0}>
                <ScreenScrollView contentInsetAdjustmentBehavior="automatic" />
              </ScreenScrollViewBottomInset>
            </WorkspaceTabBody>
          </NativeColumnLayoutMetricsContext>,
        );
      platform.Version = "14.7.1";
      expect(render()).toBe(
        '<main data-edges="top"><section data-padding-top="0"><div>never,0,83</div></section></main>',
      );
      platform.Version = "18.0";
      expect(render()).toBe(
        tab === "usage" ? "<div>automatic,0,80</div>" : "<div>automatic,0,0</div>",
      );
    }
  },
);

it.each(["pullRequests", "usage", "settings"] as const)(
  "restores missing iOS 14 window safe-area insets on non-initial %s tab",
  (tab) => {
    platform.Version = "14.7.1";
    rootMetricsState.current = {
      width: 414,
      height: 896,
      horizontalSizeClass: "compact",
      verticalBarEdge: "none",
      safeArea: { top: 44, bottom: 34, left: 0, right: 0 },
      reservedRegions: [],
    };
    const barOnlyTop = tab === "settings" ? 96 : 44;
    const insets = { top: barOnlyTop, bottom: 0, left: 0, right: 0 };
    const column = {
      width: 414,
      height: 896,
      horizontalSizeClass: "compact",
      verticalBarEdge: "none",
      safeArea: { top: barOnlyTop, bottom: 0, left: 0, right: 0 },
      reservedRegions: [],
    } as const;
    const html = renderToStaticMarkup(
      <NativeColumnLayoutMetricsContext value={column}>
        <WorkspaceTabBody tab={tab} insets={insets}>
          <ScreenScrollViewBottomInset value={tab === "usage" ? 80 : 0}>
            <ScreenScrollView contentInsetAdjustmentBehavior="automatic" />
          </ScreenScrollViewBottomInset>
          <ListInsets />
        </WorkspaceTabBody>
      </NativeColumnLayoutMetricsContext>,
    );
    expect(html).toContain('<main data-edges="top"><section data-padding-top="44">');
    expect(html).toContain("<span>0,0,0,83</span>");
    if (tab === "usage" || tab === "settings") {
      expect(html).toContain("<div>never,0,83</div>");
    }
  },
);

it.each(["pullRequests", "issues", "usage", "settings", "workflows", "threads"] as const)(
  "places the top safe area exactly once for %s, including while a tab is warming up",
  (tab) => {
    rootMetricsState.current = null;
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
