import { describe, expect, it, vi } from "vite-plus/test";

vi.mock("expo", () => ({
  requireOptionalNativeModule: () => null,
}));
vi.mock("react-native", () => ({
  Platform: { OS: "ios" },
}));

import {
  EMPTY_TAILSCALE_STATUS,
  deriveTailscaleBadgeState,
  extractTailscaleHost,
  isTailscaleAvailable,
  isTailscaleHostname,
  normalizeTailscalePingResult,
  normalizeTailscaleStatus,
} from "./tailscale";

describe("tailscale native bridge helpers", () => {
  it("detects Tailscale MagicDNS, CGNAT IPv4, and ULA IPv6 hosts", () => {
    expect(isTailscaleHostname("zzz.tailb7e169.ts.net")).toBe(true);
    expect(isTailscaleHostname("ZZZ.TAILB7E169.TS.NET.")).toBe(true);
    expect(isTailscaleHostname("100.104.144.42")).toBe(true);
    expect(isTailscaleHostname("100.64.0.1")).toBe(true);
    expect(isTailscaleHostname("100.127.255.254")).toBe(true);
    expect(isTailscaleHostname("[fd7a:115c:a1e0::3501:91d6]")).toBe(true);

    expect(isTailscaleHostname("100.63.255.255")).toBe(false);
    expect(isTailscaleHostname("100.128.0.1")).toBe(false);
    expect(isTailscaleHostname("192.168.8.185")).toBe(false);
    expect(isTailscaleHostname("example.com")).toBe(false);
    expect(isTailscaleHostname("fakets.net")).toBe(false);
  });

  it("extracts Tailscale hosts from URLs", () => {
    expect(extractTailscaleHost("https://zzz.tailb7e169.ts.net/ws")).toBe("zzz.tailb7e169.ts.net");
    expect(extractTailscaleHost("http://100.104.144.42:3773/")).toBe("100.104.144.42");
    expect(extractTailscaleHost("http://192.168.8.185:3773/")).toBeNull();
    expect(extractTailscaleHost("not-a-url")).toBeNull();
  });

  it("normalizes native status snapshots and sorts fields safely", () => {
    const status = normalizeTailscaleStatus({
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
          rxBytes: 1200,
          txBytes: 800,
        },
      ],
    });
    expect(status.running).toBe(true);
    expect(status.selfIPs).toEqual(["100.118.175.107"]);
    expect(status.peers).toHaveLength(1);
    expect(status.peers[0]?.curAddr).toBe("192.168.8.185:41641");
    expect(deriveTailscaleBadgeState(status)).toBe("connected");
  });

  it("derives status badges cleanly across states", () => {
    expect(deriveTailscaleBadgeState(EMPTY_TAILSCALE_STATUS)).toBe("off");
    expect(
      deriveTailscaleBadgeState({
        ...EMPTY_TAILSCALE_STATUS,
        enabled: true,
        running: true,
        backendState: "NeedsLogin",
        authURL: "https://login.tailscale.com/a/abc",
      }),
    ).toBe("sign_in");
    expect(
      deriveTailscaleBadgeState({
        ...EMPTY_TAILSCALE_STATUS,
        enabled: true,
        running: true,
        backendState: "Starting",
      }),
    ).toBe("connecting");
  });

  it("normalizes ping diagnostics and handles missing native module", () => {
    expect(isTailscaleAvailable()).toBe(false);
    const ping = normalizeTailscalePingResult(
      {
        ok: true,
        ip: "100.104.144.42",
        discoLatencyMs: 5.2,
        discoEndpoint: "192.168.8.185:41641",
        tsmpLatencyMs: 12.4,
      },
      "zzz",
    );
    expect(ping.ok).toBe(true);
    expect(ping.discoEndpoint).toBe("192.168.8.185:41641");
    expect(ping.tsmpLatencyMs).toBe(12.4);
  });
});
