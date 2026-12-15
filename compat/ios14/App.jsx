import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Alert,
  // oxlint-disable-next-line no-restricted-imports -- The iOS 14 React 18 target cannot load the app's React 19 list adapter.
  FlatList,
  KeyboardAvoidingView,
  Modal,
  Pressable,
  SafeAreaView,
  SectionList,
  StatusBar,
  StyleSheet,
  Text,
  TextInput,
  View,
  useColorScheme,
} from "react-native";
import { CameraView, useCameraPermissions } from "expo-camera";
import * as SecureStore from "expo-secure-store";
import { randomUUID } from "expo-crypto";
import { formatMessageTimestamp } from "./generated/runtime.mjs";
import { messageCommand, pairing, threadGroups } from "./protocol.mjs";
import { openSession, pair } from "./connection.mjs";

const storageKey = "relay-classic.direct";
const dark = {
  base: "#0c0c0e",
  fg: "#f7f7f9",
  muted: "#99999f",
  layer: "#202024",
  accent: "#6797ff",
};
const light = {
  base: "#ffffff",
  fg: "#18181b",
  muted: "#71717a",
  layer: "#f2f2f5",
  accent: "#2459da",
};

export default function App() {
  const colors = useColorScheme() === "dark" ? dark : light;
  const [account, setAccount] = useState(undefined);
  const [workspace, setWorkspace] = useState(null);
  const [chat, setChat] = useState(null);
  const [problem, setProblem] = useState("");
  const [busy, setBusy] = useState(false);
  const [draft, setDraft] = useState("");
  const [input, setInput] = useState("");
  const [search, setSearch] = useState("");
  const [scanning, setScanning] = useState(false);
  const [collapsed, setCollapsed] = useState(new Set());
  const [permission, ask] = useCameraPermissions();
  const session = useRef(null);
  const scanLock = useRef(false);
  const sending = useRef(false);
  const title = { color: colors.fg };
  const muted = { color: colors.muted };
  const field = [s.field, title, { backgroundColor: colors.layer }];
  const action = (label, press, disabled = false) => (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={label}
      onPress={press}
      disabled={disabled}
      hitSlop={6}
      style={[s.action, disabled && s.disabled]}
    >
      <Text style={[s.label, { color: colors.accent }]}>{label}</Text>
    </Pressable>
  );
  useEffect(() => {
    SecureStore.getItemAsync(storageKey)
      .then((value) => {
        const parsed = value && JSON.parse(value);
        setAccount(parsed?.base && parsed?.token ? parsed : null);
      })
      .catch(() => {
        setProblem("无法读取钥匙串，请重新配对。");
        setAccount(null);
      });
  }, []);
  useEffect(() => {
    if (!account) return;
    let cancelled = false;
    const error = (text) => {
      if (cancelled) return;
      setProblem(text);
      sending.current = false;
      setBusy(false);
    };
    openSession(account, {
      list: setWorkspace,
      detail: setChat,
      error,
      confirmed: (success) => {
        sending.current = false;
        setBusy(false);
        if (success) setDraft("");
        else Alert.alert("操作未确认", "请先核对电脑端的会话记录和授权。");
      },
    })
      .then((connection) => {
        if (cancelled) connection.stop();
        else session.current = connection;
      })
      .catch(() => error("无法连接电脑，请检查网络或重新配对。"));
    return () => {
      cancelled = true;
      session.current?.stop();
      session.current = null;
    };
  }, [account]);

  const rows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return threadGroups(workspace)
      .map((group) => {
        const matches = q
          ? group.data.filter((t) => (t.title || "").toLowerCase().includes(q))
          : group.data;
        const closed = !q && collapsed.has(group.key);
        return { ...group, count: matches.length, closed, data: closed ? [] : matches };
      })
      .filter((group) => group.count);
  }, [workspace, search, collapsed]);
  const current = chat && workspace?.threads.find((t) => t.id === chat.id);
  const newestFirst = useMemo(() => chat?.messages?.slice().reverse() ?? [], [chat?.messages]);

  async function save(target) {
    setBusy(true);
    setProblem("");
    try {
      const next = await pair(target);
      await SecureStore.setItemAsync(storageKey, JSON.stringify(next), {
        keychainAccessible: SecureStore.WHEN_UNLOCKED_THIS_DEVICE_ONLY,
      });
      setInput("");
      setAccount(next);
    } catch {
      setProblem("配对或保存失败，请检查网络并创建新的配对链接。");
    } finally {
      setBusy(false);
    }
  }
  function review(raw) {
    setScanning(false);
    let target;
    try {
      target = pairing(raw);
    } catch {
      setProblem("请使用电脑生成的完整配对链接，远程地址须使用 HTTPS。");
      return;
    }
    Alert.alert("连接到此电脑？", target.base, [
      { text: "取消", style: "cancel" },
      { text: "配对", onPress: () => save(target) },
    ]);
  }
  function unlink() {
    Alert.alert("移除此电脑？", "只清除此应用中的本地配对。", [
      { text: "取消", style: "cancel" },
      {
        text: "移除",
        style: "destructive",
        onPress: async () => {
          try {
            await SecureStore.deleteItemAsync(storageKey);
          } catch {
            Alert.alert("未能清除钥匙串");
            return;
          }
          setAccount(null);
          setProblem("");
          setWorkspace(null);
          setChat(null);
          setSearch("");
          setDraft("");
          setCollapsed(new Set());
        },
      },
    ]);
  }
  function send(command) {
    if (!account.write || sending.current || !session.current?.dispatch(command)) return;
    sending.current = true;
    setBusy(true);
  }
  function compose() {
    if (!current || !account.write || busy) return;
    if (draft.trim()) send(messageCommand(current, draft, randomUUID));
    else if (current.activeRunId)
      Alert.alert("停止当前任务？", current.title, [
        { text: "取消", style: "cancel" },
        {
          text: "停止",
          style: "destructive",
          onPress: () =>
            send({
              type: "run.interrupt",
              commandId: randomUUID(),
              threadId: current.id,
              runId: current.activeRunId,
            }),
        },
      ]);
  }
  const header = (
    <View style={s.bar}>
      <Text style={[s.brand, title]}>
        Relay<Text style={muted}> Classic</Text>
      </Text>
      {account && action("移除配对", unlink, busy)}
    </View>
  );
  return (
    <SafeAreaView style={[s.root, { backgroundColor: colors.base }]}>
      <StatusBar barStyle={colors === dark ? "light-content" : "dark-content"} />
      <KeyboardAvoidingView behavior="padding" style={s.root}>
        {account === undefined ? (
          <ActivityIndicator style={s.root} />
        ) : !account ? (
          <>
            {header}
            <View style={s.pair}>
              <Text style={[s.heading, title]}>连接到电脑</Text>
              <Text style={[s.body, muted]}>在 T3 Code 的「设置 → 共享与访问」中创建链接。</Text>
              <TextInput
                value={input}
                onChangeText={setInput}
                autoCapitalize="none"
                autoCorrect={false}
                secureTextEntry
                placeholder="粘贴配对链接"
                placeholderTextColor={colors.muted}
                style={field}
              />
              <Pressable
                disabled={busy}
                style={[s.cta, { backgroundColor: colors.accent }]}
                onPress={async () => {
                  if (!(permission?.granted || (await ask()).granted)) {
                    setProblem("请在系统设置中开启相机权限，或粘贴配对链接。");
                    return;
                  }
                  scanLock.current = false;
                  setScanning(true);
                }}
              >
                <Text style={s.white}>扫描二维码</Text>
              </Pressable>
              {busy ? (
                <ActivityIndicator />
              ) : (
                action("使用链接配对", () => review(input), !input.trim())
              )}
              {!!problem && <Text style={muted}>{problem}</Text>}
            </View>
            <Modal visible={scanning} onRequestClose={() => setScanning(false)}>
              <SafeAreaView style={s.root}>
                {scanning && (
                  <CameraView
                    style={s.root}
                    barcodeScannerSettings={{ barcodeTypes: ["qr"] }}
                    onBarcodeScanned={({ data }) => {
                      if (scanLock.current) return;
                      scanLock.current = true;
                      review(data);
                    }}
                  />
                )}
                {action("取消", () => setScanning(false))}
              </SafeAreaView>
            </Modal>
          </>
        ) : problem ? (
          <>
            {header}
            <View style={s.pair}>
              <Text style={[s.body, title]}>{problem}</Text>
              {action("重新连接", () => {
                setDraft("");
                setProblem("");
                setWorkspace(null);
                setChat(null);
                setAccount({ ...account });
              })}
            </View>
          </>
        ) : !chat ? (
          <>
            {header}
            <TextInput
              value={search}
              onChangeText={setSearch}
              placeholder="搜索会话"
              clearButtonMode="while-editing"
              placeholderTextColor={colors.muted}
              style={[field, s.search]}
            />
            {!workspace ? (
              <ActivityIndicator style={s.root} />
            ) : (
              <SectionList
                sections={rows}
                keyExtractor={(item) => item.id}
                keyboardShouldPersistTaps="handled"
                ListEmptyComponent={
                  <Text style={[s.empty, muted]}>{search ? "没有匹配的会话" : "暂无会话"}</Text>
                }
                renderSectionHeader={({ section }) => (
                  <Pressable
                    style={[s.bar, { backgroundColor: colors.base }]}
                    onPress={() => {
                      const next = new Set(collapsed);
                      if (next.has(section.key)) next.delete(section.key);
                      else next.add(section.key);
                      setCollapsed(next);
                    }}
                  >
                    <Text numberOfLines={1} style={[s.label, title, s.root]}>
                      {section.closed ? "›" : "⌄"}　{section.title}
                    </Text>
                    <Text style={muted}>{section.count}</Text>
                  </Pressable>
                )}
                renderItem={({ item }) => (
                  <Pressable
                    style={[s.row, { borderColor: colors.layer }]}
                    onPress={() => session.current?.select(item.id)}
                  >
                    <Text numberOfLines={1} style={[s.body, title, s.root]}>
                      {item.title || "新会话"}
                    </Text>
                    <Text style={[s.small, item.activeRunId ? { color: colors.accent } : muted]}>
                      {item.activeRunId ? "运行中" : formatMessageTimestamp(item.updatedAt)}
                    </Text>
                  </Pressable>
                )}
              />
            )}
          </>
        ) : (
          <>
            <View style={s.bar}>
              <Pressable
                accessibilityRole="button"
                disabled={busy}
                style={s.action}
                onPress={() => {
                  session.current?.select(null);
                  setChat(null);
                  setDraft("");
                }}
              >
                <Text style={[s.label, { color: colors.accent }]}>‹ 会话</Text>
              </Pressable>
              <Text numberOfLines={1} style={[s.label, title, s.root]}>
                {current?.title || "会话"}
              </Text>
            </View>
            {chat.failed ? (
              <View style={s.pair}>
                <Text style={muted}>此会话同步中断。</Text>
                <Pressable
                  accessibilityRole="button"
                  style={s.action}
                  onPress={() => session.current?.select(chat.id)}
                >
                  <Text style={[s.label, { color: colors.accent }]}>重新读取</Text>
                </Pressable>
              </View>
            ) : !chat.messages ? (
              <ActivityIndicator style={s.root} />
            ) : (
              <FlatList
                inverted
                data={newestFirst}
                keyExtractor={(m) => m.id}
                style={s.root}
                keyboardDismissMode="interactive"
                renderItem={({ item }) => (
                  <View
                    style={[
                      s.message,
                      item.role === "user" && s.mine,
                      item.role === "user" && { backgroundColor: colors.layer },
                    ]}
                  >
                    <Text selectable style={[s.body, title]}>
                      {item.text || "附件"}
                    </Text>
                    <Text style={[s.small, muted]}>{formatMessageTimestamp(item.createdAt)}</Text>
                  </View>
                )}
              />
            )}
            <View style={s.bar}>
              <TextInput
                multiline
                style={[field, s.root]}
                editable={!!current && account.write && !busy}
                placeholder={account.write ? "询问项目，或输入命令" : "此连接为只读"}
                placeholderTextColor={colors.muted}
                value={draft}
                onChangeText={setDraft}
              />
              <Pressable
                accessibilityRole="button"
                style={s.action}
                onPress={compose}
                disabled={
                  busy ||
                  !current ||
                  !account.write ||
                  !chat.messages ||
                  chat.failed ||
                  (!draft.trim() && !current.activeRunId)
                }
              >
                <Text style={[s.label, { color: colors.accent }]}>
                  {!draft.trim() && current?.activeRunId
                    ? "停止"
                    : current?.activeRunId
                      ? "排队"
                      : "发送"}
                </Text>
              </Pressable>
            </View>
          </>
        )}
      </KeyboardAvoidingView>
    </SafeAreaView>
  );
}

const s = StyleSheet.create({
  root: { flex: 1 },
  bar: {
    flexDirection: "row",
    alignItems: "center",
    gap: 10,
    paddingHorizontal: 18,
    minHeight: 52,
    paddingVertical: 5,
  },
  brand: { fontSize: 24, fontWeight: "700", flex: 1 },
  heading: { fontSize: 26, fontWeight: "700" },
  body: { fontSize: 16, lineHeight: 23 },
  small: { fontSize: 12, marginTop: 3 },
  label: { fontSize: 16, fontWeight: "600" },
  action: { alignItems: "center", justifyContent: "center", minHeight: 42 },
  disabled: { opacity: 0.4 },
  pair: { flex: 1, justifyContent: "center", gap: 14, padding: 26 },
  field: {
    fontSize: 16,
    borderRadius: 18,
    paddingHorizontal: 16,
    paddingVertical: 12,
    minHeight: 44,
    maxHeight: 116,
  },
  cta: { alignItems: "center", padding: 14, borderRadius: 24 },
  white: { fontSize: 17, fontWeight: "600", color: "white" },
  search: { marginHorizontal: 16, marginVertical: 8 },
  row: {
    flexDirection: "row",
    paddingLeft: 40,
    paddingRight: 18,
    alignItems: "center",
    gap: 12,
    paddingVertical: 14,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  empty: { textAlign: "center", paddingTop: 64 },
  message: { marginHorizontal: 18, marginVertical: 9, gap: 4 },
  mine: { alignSelf: "flex-end", maxWidth: "85%", padding: 14, borderRadius: 20 },
});
