import * as Clipboard from "expo-clipboard";
import * as WebBrowser from "expo-web-browser";
import { T, useGT } from "gt-react-native";
import { useEffect, useState } from "react";
import { View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

import { AppText as Text } from "../../components/ui/AppText";
import { Button } from "../../components/ui/Button";
import { ScreenScrollView as ScrollView } from "../../components/ui/ScreenScrollView";
import {
  EMPTY_TAILSCALE_STATUS,
  getTailscaleStatus,
  isTailscaleAvailable,
  logoutTailscale,
  pingTailscalePeer,
  setTailscaleEnabled,
  subscribeTailscaleStatus,
  type TailscalePeer,
  type TailscalePingResult,
  type TailscaleStatus,
} from "../../native/tailscale";
import { SettingsScreen } from "./components/SettingsScreen";
import { SettingsSection } from "./components/SettingsSection";
import { SettingsSwitchRow } from "./components/SettingsSwitchRow";

type Translator = ReturnType<typeof useGT>;

function formatBackendStateLabel(status: TailscaleStatus, gt: Translator): string {
  if (!status.enabled && !status.running) return gt("Off");
  switch (status.backendState) {
    case "Running":
      return gt("Connected");
    case "NeedsLogin":
      return gt("Sign in required");
    case "Starting":
    case "NoState":
      return gt("Connecting…");
    case "Stopped":
      return gt("Off");
    default:
      return status.backendState;
  }
}

function formatPeerPath(peer: TailscalePeer, gt: Translator): string {
  if (!peer.online) return gt("Offline");
  if (peer.curAddr) return gt("Direct ({addr})", { addr: peer.curAddr });
  if (peer.relay) return gt("Relay ({relay})", { relay: peer.relay });
  return gt("Online");
}

function formatPingSummary(result: TailscalePingResult, gt: Translator): string {
  if (result.error) return result.error;
  const parts: string[] = [];
  if (result.discoEndpoint) {
    const ms = result.discoLatencyMs !== undefined ? `${result.discoLatencyMs.toFixed(1)} ms` : "";
    parts.push(
      ms
        ? gt("Direct {endpoint} {ms}", { endpoint: result.discoEndpoint, ms })
        : gt("Direct {endpoint}", { endpoint: result.discoEndpoint }),
    );
  } else if (result.discoDerp) {
    const ms = result.discoLatencyMs !== undefined ? `${result.discoLatencyMs.toFixed(0)} ms` : "";
    parts.push(ms ? `DERP(${result.discoDerp}) ${ms}` : `DERP(${result.discoDerp})`);
  }
  if (result.tsmpError) {
    parts.push(`WireGuard: ${result.tsmpError}`);
  } else if (result.tsmpLatencyMs !== undefined && result.tsmpLatencyMs > 0) {
    parts.push(`WireGuard ${result.tsmpLatencyMs.toFixed(1)} ms`);
  }
  return parts.join(" · ") || (result.ok ? gt("OK") : gt("No response"));
}

function InfoRow(props: {
  readonly label: string;
  readonly value: string;
  readonly separated?: boolean;
}) {
  return (
    <View
      className={`flex-row items-center justify-between gap-3 bg-grouped-card px-4 py-3 ${
        props.separated ? "border-t border-border-subtle" : ""
      }`}
    >
      <Text textRole="body" className="text-foreground-muted">
        {props.label}
      </Text>
      <Text
        textRole="body"
        selectable
        numberOfLines={1}
        className="min-w-0 flex-1 text-right font-t3-medium text-foreground"
      >
        {props.value}
      </Text>
    </View>
  );
}

export function SettingsTailscaleRouteScreen() {
  const gt = useGT();
  const insets = useSafeAreaInsets();
  const available = isTailscaleAvailable();
  const [status, setStatus] = useState<TailscaleStatus>(EMPTY_TAILSCALE_STATUS);
  const [busy, setBusy] = useState(false);
  const [copiedUrl, setCopiedUrl] = useState(false);
  const [pingingTarget, setPingingTarget] = useState<string | null>(null);
  const [pingResults, setPingResults] = useState<Readonly<Record<string, TailscalePingResult>>>({});

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- loads initial native tsnet status and subscribes to live status events from the in-process Tailscale engine
  useEffect(() => {
    if (!available) return;
    let mounted = true;
    void getTailscaleStatus().then((next) => {
      if (mounted) setStatus(next);
    });
    const unsubscribe = subscribeTailscaleStatus((next) => {
      if (mounted) setStatus(next);
    });
    return () => {
      mounted = false;
      unsubscribe();
    };
  }, [available]);

  const handleToggle = (nextEnabled: boolean) => {
    if (busy) return;
    setBusy(true);
    void setTailscaleEnabled(nextEnabled)
      .then((next) => setStatus(next))
      .finally(() => setBusy(false));
  };

  const handleRefresh = () => {
    if (busy) return;
    setBusy(true);
    void getTailscaleStatus()
      .then((next) => setStatus(next))
      .finally(() => setBusy(false));
  };

  const handleOpenAuth = () => {
    if (!status.authURL) return;
    void WebBrowser.openBrowserAsync(status.authURL).then(() =>
      getTailscaleStatus().then((next) => setStatus(next)),
    );
  };

  const handleCopyAuth = () => {
    if (!status.authURL) return;
    void Clipboard.setStringAsync(status.authURL).then(() => setCopiedUrl(true));
  };

  const handleLogout = () => {
    if (busy) return;
    setBusy(true);
    void logoutTailscale()
      .then((next) => {
        setStatus(next);
        setPingResults({});
      })
      .finally(() => setBusy(false));
  };

  const handlePingPeer = (peer: TailscalePeer) => {
    const target = peer.ips[0] ?? peer.dnsName ?? peer.hostName;
    if (!target || pingingTarget !== null) return;
    setPingingTarget(target);
    void pingTailscalePeer(target)
      .then((res) => {
        setPingResults((prev) => ({ ...prev, [target]: res }));
        return getTailscaleStatus().then((next) => setStatus(next));
      })
      .finally(() => setPingingTarget(null));
  };

  const needsSignIn =
    status.enabled && status.authURL.length > 0 && status.backendState !== "Running";
  const selfIP = status.selfIPs[0] ?? "-";

  return (
    <SettingsScreen
      title="Tailscale"
      refresh={
        available
          ? {
              accessibilityLabel: gt("Refresh"),
              disabled: busy,
              onPress: handleRefresh,
            }
          : undefined
      }
    >
      <ScrollView
        contentInsetAdjustmentBehavior="automatic"
        showsVerticalScrollIndicator={false}
        className="flex-1"
        contentContainerClassName="gap-4 px-5 pt-4"
        contentContainerStyle={{ paddingBottom: Math.max(insets.bottom, 18) + 18 }}
      >
        <SettingsSection
          title={gt("Built-in Tailscale")}
          footer={gt(
            "Uses official Tailscale inside the app to route *.ts.net and 100.64.0.0/10 traffic directly, bypassing third-party VPN modules.",
          )}
        >
          <SettingsSwitchRow
            label={gt("Enable built-in Tailscale")}
            subtitle={
              available ? formatBackendStateLabel(status, gt) : gt("Unavailable on this build")
            }
            value={status.enabled}
            disabled={!available || busy}
            onValueChange={handleToggle}
          />
        </SettingsSection>

        {needsSignIn ? (
          <SettingsSection
            title={gt("Authorization")}
            footer={gt(
              "Sign in with your Tailscale account in the browser. Connection completes automatically once authorized.",
            )}
          >
            <View className="gap-3 bg-grouped-card p-4">
              <Text textRole="body" className="text-foreground">
                <T>This device needs authorization to join your tailnet.</T>
              </Text>
              <View className="flex-row flex-wrap gap-2">
                <Button
                  label={gt("Sign in to Tailscale")}
                  tone="primary"
                  size="compact"
                  onPress={handleOpenAuth}
                />
                <Button
                  label={copiedUrl ? gt("Copied link") : gt("Copy link")}
                  tone="secondary"
                  size="compact"
                  onPress={handleCopyAuth}
                />
              </View>
            </View>
          </SettingsSection>
        ) : null}

        {status.enabled || status.running ? (
          <SettingsSection title={gt("Status")}>
            <InfoRow label={gt("State")} value={formatBackendStateLabel(status, gt)} />
            <InfoRow label={gt("Tailscale IP")} value={selfIP} separated />
            {status.selfDNSName ? (
              <InfoRow label="MagicDNS" value={status.selfDNSName} separated />
            ) : null}
            {status.tailnetName ? (
              <InfoRow label={gt("Tailnet")} value={status.tailnetName} separated />
            ) : null}
            {status.defaultInterface ? (
              <InfoRow label={gt("Physical interface")} value={status.defaultInterface} separated />
            ) : null}
            {status.bridgePort > 0 ? (
              <InfoRow
                label={gt("Local bridge")}
                value={`127.0.0.1:${status.bridgePort}`}
                separated
              />
            ) : null}
            {status.recentError ? (
              <View className="border-t border-border-subtle bg-grouped-card px-4 py-3">
                <Text textRole="footnote" className="text-danger-foreground">
                  {status.recentError}
                </Text>
              </View>
            ) : null}
          </SettingsSection>
        ) : null}

        {status.peers.length > 0 ? (
          <SettingsSection title={gt("Tailnet devices")}>
            {status.peers.map((peer, index) => {
              const target = peer.ips[0] ?? peer.dnsName ?? peer.hostName;
              const ping = target ? pingResults[target] : undefined;
              const isPinging = pingingTarget === target;
              return (
                <View
                  key={peer.dnsName || peer.hostName || String(index)}
                  className={`gap-2 bg-grouped-card px-4 py-3 ${
                    index > 0 ? "border-t border-border-subtle" : ""
                  }`}
                >
                  <View className="flex-row items-center justify-between gap-3">
                    <View className="min-w-0 flex-1 gap-0.5">
                      <Text
                        textRole="body"
                        numberOfLines={1}
                        className="font-t3-medium text-foreground"
                      >
                        {peer.hostName || peer.dnsName}
                      </Text>
                      <Text textRole="footnote" numberOfLines={1} className="text-foreground-muted">
                        {[peer.ips[0], formatPeerPath(peer, gt)].filter(Boolean).join(" · ")}
                      </Text>
                    </View>
                    {peer.online && target ? (
                      <Button
                        label={gt("Ping")}
                        tone="secondary"
                        size="compact"
                        loading={isPinging}
                        disabled={pingingTarget !== null && !isPinging}
                        onPress={() => handlePingPeer(peer)}
                      />
                    ) : null}
                  </View>
                  {ping ? (
                    <Text
                      textRole="footnote"
                      selectable
                      className={ping.ok ? "text-primary-text" : "text-danger-foreground"}
                    >
                      {formatPingSummary(ping, gt)}
                    </Text>
                  ) : null}
                </View>
              );
            })}
          </SettingsSection>
        ) : null}

        {status.enabled || status.running || status.selfIPs.length > 0 ? (
          <SettingsSection>
            <View className="bg-grouped-card p-4">
              <Button
                label={gt("Sign out of Tailscale")}
                tone="danger"
                size="compact"
                disabled={busy}
                onPress={handleLogout}
              />
            </View>
          </SettingsSection>
        ) : null}
      </ScrollView>
    </SettingsScreen>
  );
}
