import { requireOptionalNativeModule } from "expo";
import { Platform } from "react-native";

export interface TailscalePeer {
  readonly hostName: string;
  readonly dnsName: string;
  readonly ips: readonly string[];
  readonly online: boolean;
  readonly active: boolean;
  readonly curAddr: string;
  readonly relay: string;
  readonly rxBytes: number;
  readonly txBytes: number;
  readonly lastHandshake?: string;
}

export interface TailscaleStatus {
  readonly enabled: boolean;
  readonly running: boolean;
  readonly backendState: string;
  readonly authURL: string;
  readonly bridgePort: number;
  readonly hostname: string;
  readonly selfIPs: readonly string[];
  readonly selfDNSName: string;
  readonly selfHostName: string;
  readonly tailnetName: string;
  readonly health: readonly string[];
  readonly defaultInterface: string;
  readonly peers: readonly TailscalePeer[];
  readonly recentError: string;
}

export interface TailscalePingResult {
  readonly ok: boolean;
  readonly target: string;
  readonly ip?: string;
  readonly discoLatencyMs?: number;
  readonly discoEndpoint?: string;
  readonly discoDerp?: string;
  readonly discoError?: string;
  readonly tsmpLatencyMs?: number;
  readonly tsmpError?: string;
  readonly error?: string;
}

interface NativeTailscaleModule {
  isAvailable(): boolean;
  getEnabled(): boolean;
  getHostname(): string;
  setHostname(value: string): void;
  setEnabled(enabled: boolean): Promise<Record<string, unknown>>;
  start(authKey: string | null): Promise<Record<string, unknown>>;
  stop(): Promise<Record<string, unknown>>;
  logout(): Promise<Record<string, unknown>>;
  getStatus(): Promise<Record<string, unknown>>;
  ping(hostOrIP: string): Promise<Record<string, unknown>>;
  addListener(
    event: "statusChanged",
    listener: (payload: Record<string, unknown>) => void,
  ): { remove(): void };
}

export const EMPTY_TAILSCALE_STATUS: TailscaleStatus = {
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

const LOCAL_DAEMON_ORIGIN = "http://127.0.0.1:18510";

function localDaemonToken(): string {
  return process.env.EXPO_PUBLIC_T3_TSNET_LOCAL_TOKEN?.trim() ?? "";
}

function usesLocalDaemonFallback(): boolean {
  return getNativeModule() === null && Platform.OS === "ios" && localDaemonToken().length > 0;
}

const localListeners = new Set<(status: TailscaleStatus) => void>();
let localPollTimer: ReturnType<typeof setInterval> | null = null;
let lastLocalStatusKey = "";
let lastLocalEnabled = false;
let lastSyncedBridgeEnabled: boolean | null = null;
let lastLocalHostname = "relay-modern-ios";

function emitLocalStatus(status: TailscaleStatus): void {
  lastLocalEnabled = status.enabled;
  if (status.hostname) lastLocalHostname = status.hostname;
  if (usesLocalDaemonFallback() && lastSyncedBridgeEnabled !== status.enabled) {
    lastSyncedBridgeEnabled = status.enabled;
    void callLocalDaemon("/_t3ctrl/status", { desiredEnabled: status.enabled }).catch(
      () => undefined,
    );
  }
  const key = JSON.stringify(status);
  if (key === lastLocalStatusKey) return;
  lastLocalStatusKey = key;
  for (const listener of localListeners) {
    listener(status);
  }
}

async function callLocalDaemon(
  path: string,
  options?: {
    readonly method?: "GET" | "POST";
    readonly body?: Record<string, unknown>;
    readonly desiredEnabled?: boolean;
  },
): Promise<unknown> {
  const headers: Record<string, string> = {
    "X-T3-Control-Secret": localDaemonToken(),
  };
  if (options?.desiredEnabled !== undefined) {
    headers["X-T3-Desired-Enabled"] = options.desiredEnabled ? "1" : "0";
  }
  if (options?.body !== undefined) {
    headers["Content-Type"] = "application/json";
  }
  const response = await fetch(`${LOCAL_DAEMON_ORIGIN}${path}`, {
    method: options?.method ?? "GET",
    headers,
    ...(options?.body !== undefined ? { body: JSON.stringify(options.body) } : {}),
  });
  if (!response.ok) {
    throw new Error(`local tsnetd HTTP ${response.status}`);
  }
  return response.json();
}

function startLocalPolling(): void {
  if (localPollTimer !== null) return;
  localPollTimer = setInterval(() => {
    if (localListeners.size === 0) {
      stopLocalPolling();
      return;
    }
    void callLocalDaemon("/_t3ctrl/status")
      .then((raw) => emitLocalStatus(normalizeTailscaleStatus(raw)))
      .catch(() => undefined);
  }, 2000);
}

function stopLocalPolling(): void {
  if (localPollTimer !== null) {
    clearInterval(localPollTimer);
    localPollTimer = null;
  }
}

function stringOf(value: unknown, fallback = ""): string {
  return typeof value === "string" ? value : fallback;
}

function numberOf(value: unknown, fallback = 0): number {
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
}

function stringArrayOf(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is string => typeof item === "string");
}

function normalizePeer(raw: unknown): TailscalePeer | null {
  if (typeof raw !== "object" || raw === null) return null;
  const record = raw as Record<string, unknown>;
  return {
    hostName: stringOf(record.hostName),
    dnsName: stringOf(record.dnsName),
    ips: stringArrayOf(record.ips),
    online: Boolean(record.online),
    active: Boolean(record.active),
    curAddr: stringOf(record.curAddr),
    relay: stringOf(record.relay),
    rxBytes: numberOf(record.rxBytes),
    txBytes: numberOf(record.txBytes),
    ...(typeof record.lastHandshake === "string" && record.lastHandshake.length > 0
      ? { lastHandshake: record.lastHandshake }
      : {}),
  };
}

export function normalizeTailscaleStatus(raw: unknown): TailscaleStatus {
  if (typeof raw !== "object" || raw === null) {
    return EMPTY_TAILSCALE_STATUS;
  }
  const record = raw as Record<string, unknown>;
  const rawPeers = Array.isArray(record.peers) ? record.peers : [];
  const peers: TailscalePeer[] = [];
  for (const item of rawPeers) {
    const peer = normalizePeer(item);
    if (peer !== null) peers.push(peer);
  }
  return {
    enabled: Boolean(record.enabled),
    running: Boolean(record.running),
    backendState: stringOf(record.backendState, "Stopped"),
    authURL: stringOf(record.authURL),
    bridgePort: numberOf(record.bridgePort),
    hostname: stringOf(record.hostname),
    selfIPs: stringArrayOf(record.selfIPs),
    selfDNSName: stringOf(record.selfDNSName),
    selfHostName: stringOf(record.selfHostName),
    tailnetName: stringOf(record.tailnetName),
    health: stringArrayOf(record.health),
    defaultInterface: stringOf(record.defaultInterface),
    peers,
    recentError: stringOf(record.recentError),
  };
}

export function normalizeTailscalePingResult(raw: unknown, target: string): TailscalePingResult {
  if (typeof raw !== "object" || raw === null) {
    return { ok: false, target, error: "invalid_response" };
  }
  const record = raw as Record<string, unknown>;
  return {
    ok: Boolean(record.ok),
    target: stringOf(record.target, target),
    ...(typeof record.ip === "string" ? { ip: record.ip } : {}),
    ...(typeof record.discoLatencyMs === "number" ? { discoLatencyMs: record.discoLatencyMs } : {}),
    ...(typeof record.discoEndpoint === "string" ? { discoEndpoint: record.discoEndpoint } : {}),
    ...(typeof record.discoDerp === "string" ? { discoDerp: record.discoDerp } : {}),
    ...(typeof record.discoError === "string" ? { discoError: record.discoError } : {}),
    ...(typeof record.tsmpLatencyMs === "number" ? { tsmpLatencyMs: record.tsmpLatencyMs } : {}),
    ...(typeof record.tsmpError === "string" ? { tsmpError: record.tsmpError } : {}),
    ...(typeof record.error === "string" ? { error: record.error } : {}),
  };
}

export function isTailscaleHostname(host: string): boolean {
  const cleaned = host
    .trim()
    .toLowerCase()
    .replace(/\.+$/, "")
    .replace(/^\[|\]$/g, "");
  if (!cleaned) return false;
  if (cleaned.endsWith(".ts.net")) return true;
  const v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(cleaned);
  if (v4) {
    const a = Number(v4[1]);
    const b = Number(v4[2]);
    const c = Number(v4[3]);
    const d = Number(v4[4]);
    return a === 100 && b >= 64 && b <= 127 && c <= 255 && d <= 255;
  }
  return cleaned.startsWith("fd7a:115c:a1e0:");
}

export function extractTailscaleHost(rawUrl: string): string | null {
  try {
    const parsed = new URL(rawUrl);
    return isTailscaleHostname(parsed.hostname) ? parsed.hostname : null;
  } catch {
    return null;
  }
}

export type TailscaleBadgeState = "off" | "connected" | "sign_in" | "connecting";

export function deriveTailscaleBadgeState(status: TailscaleStatus): TailscaleBadgeState {
  if (!status.enabled && !status.running) return "off";
  if (status.backendState === "Running") return "connected";
  if (status.backendState === "NeedsLogin" || status.authURL.length > 0) return "sign_in";
  if (status.backendState === "Stopped") return "off";
  return "connecting";
}

function getNativeModule(): NativeTailscaleModule | null {
  return requireOptionalNativeModule<NativeTailscaleModule>("T3Tailscale");
}

export function isTailscaleAvailable(): boolean {
  const mod = getNativeModule();
  if (mod) {
    try {
      return mod.isAvailable();
    } catch {
      return false;
    }
  }
  return usesLocalDaemonFallback();
}

export function getTailscaleEnabled(): boolean {
  const mod = getNativeModule();
  if (mod) {
    try {
      return mod.getEnabled();
    } catch {
      return false;
    }
  }
  return usesLocalDaemonFallback() ? lastLocalEnabled : false;
}

export function getTailscaleHostname(): string {
  const mod = getNativeModule();
  if (mod) {
    try {
      return mod.getHostname();
    } catch {
      return "";
    }
  }
  return usesLocalDaemonFallback() ? lastLocalHostname : "";
}

export function setTailscaleHostname(value: string): void {
  const mod = getNativeModule();
  if (mod) {
    mod.setHostname(value);
    return;
  }
  if (usesLocalDaemonFallback()) {
    lastLocalHostname = value;
    void callLocalDaemon("/_t3ctrl/hostname", {
      method: "POST",
      body: { hostname: value },
    }).catch(() => undefined);
  }
}

export async function setTailscaleEnabled(enabled: boolean): Promise<TailscaleStatus> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscaleStatus(await mod.setEnabled(enabled));
  }
  if (!usesLocalDaemonFallback()) return EMPTY_TAILSCALE_STATUS;
  try {
    const status = normalizeTailscaleStatus(
      await callLocalDaemon("/_t3ctrl/set-enabled", {
        method: "POST",
        body: { enabled },
        desiredEnabled: enabled,
      }),
    );
    emitLocalStatus(status);
    return status;
  } catch (error) {
    return { ...EMPTY_TAILSCALE_STATUS, recentError: String(error) };
  }
}

export async function startTailscale(authKey?: string): Promise<TailscaleStatus> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscaleStatus(await mod.start(authKey ?? null));
  }
  if (!usesLocalDaemonFallback()) return EMPTY_TAILSCALE_STATUS;
  try {
    const status = normalizeTailscaleStatus(
      await callLocalDaemon("/_t3ctrl/start", {
        method: "POST",
        body: { authKey: authKey ?? "" },
        desiredEnabled: true,
      }),
    );
    emitLocalStatus(status);
    return status;
  } catch (error) {
    return { ...EMPTY_TAILSCALE_STATUS, recentError: String(error) };
  }
}

export async function stopTailscale(): Promise<TailscaleStatus> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscaleStatus(await mod.stop());
  }
  if (!usesLocalDaemonFallback()) return EMPTY_TAILSCALE_STATUS;
  try {
    const status = normalizeTailscaleStatus(
      await callLocalDaemon("/_t3ctrl/stop", {
        method: "POST",
        desiredEnabled: false,
      }),
    );
    emitLocalStatus(status);
    return status;
  } catch (error) {
    return { ...EMPTY_TAILSCALE_STATUS, recentError: String(error) };
  }
}

export async function logoutTailscale(): Promise<TailscaleStatus> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscaleStatus(await mod.logout());
  }
  if (!usesLocalDaemonFallback()) return EMPTY_TAILSCALE_STATUS;
  try {
    const status = normalizeTailscaleStatus(
      await callLocalDaemon("/_t3ctrl/logout", {
        method: "POST",
        desiredEnabled: false,
      }),
    );
    emitLocalStatus(status);
    return status;
  } catch (error) {
    return { ...EMPTY_TAILSCALE_STATUS, recentError: String(error) };
  }
}

export async function getTailscaleStatus(): Promise<TailscaleStatus> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscaleStatus(await mod.getStatus());
  }
  if (!usesLocalDaemonFallback()) return EMPTY_TAILSCALE_STATUS;
  try {
    const status = normalizeTailscaleStatus(await callLocalDaemon("/_t3ctrl/status"));
    emitLocalStatus(status);
    return status;
  } catch (error) {
    return { ...EMPTY_TAILSCALE_STATUS, recentError: String(error) };
  }
}

export async function pingTailscalePeer(hostOrIP: string): Promise<TailscalePingResult> {
  const mod = getNativeModule();
  if (mod) {
    return normalizeTailscalePingResult(await mod.ping(hostOrIP), hostOrIP);
  }
  if (!usesLocalDaemonFallback()) {
    return { ok: false, target: hostOrIP, error: "unavailable" };
  }
  try {
    return normalizeTailscalePingResult(
      await callLocalDaemon("/_t3ctrl/ping", {
        method: "POST",
        body: { target: hostOrIP },
      }),
      hostOrIP,
    );
  } catch (error) {
    return { ok: false, target: hostOrIP, error: String(error) };
  }
}

export function subscribeTailscaleStatus(listener: (status: TailscaleStatus) => void): () => void {
  const mod = getNativeModule();
  if (mod) {
    const sub = mod.addListener("statusChanged", (payload) => {
      listener(normalizeTailscaleStatus(payload));
    });
    return () => sub.remove();
  }
  if (!usesLocalDaemonFallback()) return () => {};
  localListeners.add(listener);
  startLocalPolling();
  return () => {
    localListeners.delete(listener);
    if (localListeners.size === 0) {
      stopLocalPolling();
    }
  };
}
