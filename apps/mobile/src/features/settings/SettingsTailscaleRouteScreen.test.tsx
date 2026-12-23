import type { ReactNode } from "react";
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import type { TailscaleStatus } from "../../native/tailscale";

const { Children, emptyStatus, mocks } = vi.hoisted(() => {
  const emptyStatus: TailscaleStatus = {
    enabled: false,
    running: false,
    backendState: "Stopped",
    authURL: "",
    bridgePort: 0,
    hostname: "",
    selfIPs: [],
    selfDNSName: "",
    selfHostName: "",
    tailnetName: "",
    health: [],
    defaultInterface: "",
    peers: [],
    recentError: "",
  };
  return {
    Children: ({ children }: { children?: ReactNode }) => children,
    emptyStatus,
    mocks: {
      available: true,
      status: { ...emptyStatus } as TailscaleStatus,
      setEnabled: vi.fn(),
      logout: vi.fn(),
      ping: vi.fn(),
      openBrowserAsync: vi.fn(),
      setStringAsync: vi.fn(),
      listener: null as ((status: TailscaleStatus) => void) | null,
    },
  };
});

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
}));

vi.mock("react-native", () => ({
  View: Children,
}));
vi.mock("react-native-safe-area-context", () => ({ useSafeAreaInsets: () => ({ bottom: 0 }) }));
vi.mock("gt-react-native", () => ({ useGT: () => (s: string) => s }));
vi.mock("expo-web-browser", () => ({ openBrowserAsync: mocks.openBrowserAsync }));
vi.mock("expo-clipboard", () => ({ setStringAsync: mocks.setStringAsync }));
vi.mock("../../components/ui/ScreenScrollView", () => ({ ScreenScrollView: Children }));
vi.mock("../../components/ui/AppText", () => ({
  AppText: ({ children }: { children?: ReactNode }) => <span>{children}</span>,
}));
vi.mock("../../components/ui/Button", () => ({
  Button: ({
    label,
    disabled,
    onPress,
  }: {
    label: string;
    disabled?: boolean;
    onPress: () => void;
  }) => (
    <button disabled={disabled} onClick={onPress}>
      {label}
    </button>
  ),
}));
vi.mock("./components/SettingsScreen", () => ({ SettingsScreen: Children }));
vi.mock("./components/SettingsSection", () => ({
  SettingsSection: ({ title, children }: { title?: string; children?: ReactNode }) => (
    <section>
      {title ? <h2>{title}</h2> : null}
      {children}
    </section>
  ),
}));
vi.mock("./components/SettingsSwitchRow", () => ({
  SettingsSwitchRow: ({
    label,
    subtitle,
    value,
    disabled,
    onValueChange,
  }: {
    label: string;
    subtitle?: string;
    value: boolean;
    disabled?: boolean;
    onValueChange: (value: boolean) => void;
  }) => (
    <label>
      <span>{label}</span>
      <span>{subtitle}</span>
      <input
        type="checkbox"
        checked={value}
        disabled={disabled}
        onChange={(e) => onValueChange(e.target.checked)}
      />
    </label>
  ),
}));
vi.mock("../../native/tailscale", () => ({
  EMPTY_TAILSCALE_STATUS: emptyStatus,
  isTailscaleAvailable: () => mocks.available,
  getTailscaleStatus: async () => mocks.status,
  setTailscaleEnabled: (...args: unknown[]) => mocks.setEnabled(...args),
  logoutTailscale: (...args: unknown[]) => mocks.logout(...args),
  pingTailscalePeer: (...args: unknown[]) => mocks.ping(...args),
  subscribeTailscaleStatus: (cb: (status: TailscaleStatus) => void) => {
    mocks.listener = cb;
    return () => {
      mocks.listener = null;
    };
  },
}));

import { SettingsTailscaleRouteScreen } from "./SettingsTailscaleRouteScreen";

const EMPTY_TAILSCALE_STATUS = emptyStatus;

describe("SettingsTailscaleRouteScreen", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
    mocks.available = true;
    mocks.status = { ...EMPTY_TAILSCALE_STATUS };
    mocks.setEnabled.mockReset();
    mocks.logout.mockReset();
    mocks.ping.mockReset();
    mocks.openBrowserAsync.mockReset();
    mocks.setStringAsync.mockReset();
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  it("shows login button when Tailscale needs authorization and opens browser on click", async () => {
    mocks.status = {
      ...EMPTY_TAILSCALE_STATUS,
      enabled: true,
      running: true,
      backendState: "NeedsLogin",
      authURL: "https://login.tailscale.com/a/test123",
      bridgePort: 51234,
    };
    mocks.openBrowserAsync.mockResolvedValue({ type: "dismiss" });

    await act(async () => {
      root.render(<SettingsTailscaleRouteScreen />);
    });

    expect(container.textContent).toContain("Sign in to Tailscale");
    const signInBtn = Array.from(container.querySelectorAll("button")).find(
      (b) => b.textContent === "Sign in to Tailscale",
    );
    expect(signInBtn).toBeTruthy();

    await act(async () => {
      signInBtn!.click();
    });
    expect(mocks.openBrowserAsync).toHaveBeenCalledWith("https://login.tailscale.com/a/test123");
  });

  it("renders connected peers and runs live ping diagnostics", async () => {
    mocks.status = {
      ...EMPTY_TAILSCALE_STATUS,
      enabled: true,
      running: true,
      backendState: "Running",
      bridgePort: 54321,
      selfIPs: ["100.118.175.107"],
      selfDNSName: "relay-iphone.tailb7e169.ts.net",
      tailnetName: "user@example.com",
      defaultInterface: "en0",
      peers: [
        {
          hostName: "zzz",
          dnsName: "zzz.tailb7e169.ts.net",
          ips: ["100.104.144.42"],
          online: true,
          active: true,
          curAddr: "192.168.8.185:41641",
          relay: "hkg",
          rxBytes: 1000,
          txBytes: 500,
        },
      ],
    };
    mocks.ping.mockResolvedValue({
      ok: true,
      target: "100.104.144.42",
      ip: "100.104.144.42",
      discoLatencyMs: 4.8,
      discoEndpoint: "192.168.8.185:41641",
      tsmpLatencyMs: 11.2,
    });

    await act(async () => {
      root.render(<SettingsTailscaleRouteScreen />);
    });

    expect(container.textContent).toContain("100.118.175.107");
    expect(container.textContent).toContain("zzz");
    expect(container.textContent).toContain("Direct (192.168.8.185:41641)");

    const pingBtn = Array.from(container.querySelectorAll("button")).find(
      (b) => b.textContent === "Ping",
    );
    expect(pingBtn).toBeTruthy();

    await act(async () => {
      pingBtn!.click();
    });
    expect(mocks.ping).toHaveBeenCalledWith("100.104.144.42");
    expect(container.textContent).toContain("Direct 192.168.8.185:41641 4.8 ms");
    expect(container.textContent).toContain("WireGuard 11.2 ms");
  });
});
