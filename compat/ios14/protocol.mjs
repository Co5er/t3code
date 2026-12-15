import {
  readPairingAppLink,
  resolveRemotePairingTarget,
  sortThreads,
} from "./generated/runtime.mjs";

function privateHost(host) {
  if (host.endsWith(".local")) return true;
  const parts = host.split(".").map(Number);
  if (parts.length !== 4 || !parts.every((n) => Number.isInteger(n) && n >= 0 && n <= 255))
    return false;
  const [a, b] = parts;
  return (
    a === 10 ||
    (a === 192 && b === 168) ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 100 && b >= 64 && b <= 127)
  );
}

export function pairing(input) {
  const raw = input.trim();
  const target = resolveRemotePairingTarget({ pairingUrl: readPairingAppLink(raw) ?? raw });
  const url = new URL(target.httpBaseUrl);
  if (
    url.username ||
    url.password ||
    !target.credential ||
    !(url.protocol === "https:" || (url.protocol === "http:" && privateHost(url.hostname)))
  ) {
    throw new Error("Pairing requires a local address or HTTPS");
  }
  return { base: url.origin, code: target.credential };
}

export function exchange(code) {
  return new URLSearchParams({
    grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
    subject_token: code,
    subject_token_type: "urn:t3:params:oauth:token-type:environment-bootstrap",
    requested_token_type: "urn:ietf:params:oauth:token-type:access_token",
    client_label: "Relay Classic",
    client_device_type: "mobile",
    client_os: "iOS",
  }).toString();
}

export function socketAddress(base, ticket) {
  if (!ticket) throw new Error("No ticket");
  const address = new URL("/ws", base);
  address.protocol = address.protocol === "https:" ? "wss:" : "ws:";
  address.search = new URLSearchParams({
    orchestrationProtocol: "2",
    clientDeviceType: "mobile",
    clientOs: "iOS",
    clientSurface: "mobile",
    wsTicket: ticket,
  }).toString();
  return address.toString();
}

export function request(id, tag, payload) {
  return { _tag: "Request", id, tag, payload, headers: [] };
}

export function updateList(state, item) {
  if (item.kind === "snapshot") {
    const snap = item.snapshot;
    // Follow-up repository identities don't contain a full set of threads.
    if (
      item.resolvedRepositoryIdentityRoots ||
      !Array.isArray(snap?.threads) ||
      !Array.isArray(snap.projects)
    )
      return state;
    return { projects: snap.projects, threads: snap.threads.filter(visible) };
  }
  if (!state) return null;
  if (item.kind === "thread.removed" && item.location !== "archive") {
    return { ...state, threads: state.threads.filter((t) => t.id !== item.threadId) };
  }
  if (item.kind === "thread.updated" && item.thread?.id) {
    const threads = state.threads.filter((t) => t.id !== item.thread.id);
    if (item.location !== "archive" && visible(item.thread)) threads.push(item.thread);
    return { ...state, threads };
  }
  if (item.kind === "project.updated" && item.project?.id) {
    return {
      ...state,
      projects: [...state.projects.filter((p) => p.id !== item.project.id), item.project],
    };
  }
  if (item.kind === "project.removed") {
    return { ...state, projects: state.projects.filter((p) => p.id !== item.projectId) };
  }
  return state;
}

function visible(t) {
  return t?.id && !t.archivedAt && !t.deletedAt;
}

export function threadGroups(state) {
  if (!state) return [];
  const names = new Map(state.projects.map((p) => [p.id, p.title || p.name]));
  const groups = new Map();
  for (const row of sortThreads(state.threads, "updated_at")) {
    const key = row.projectId || "";
    if (!groups.has(key)) groups.set(key, { key, title: names.get(key) || "无项目", data: [] });
    groups.get(key).data.push(row);
  }
  return [...groups.values()];
}

export function updateDetail(state, item) {
  if (item.kind === "snapshot") {
    const { thread, messages } = item.projection ?? {};
    if (thread?.id !== state.id || !Array.isArray(messages)) return state;
    return { id: state.id, messages, sequence: item.snapshotSequence ?? -1 };
  }
  if (
    state.messages == null ||
    item.event?.type !== "message.updated" ||
    item.sequence <= state.sequence
  )
    return state;
  const message = item.event.payload;
  if (!message?.id || (message.threadId && message.threadId !== state.id)) return state;
  const messages = state.messages.slice();
  const index = messages.findIndex((m) => m.id === message.id);
  messages[index < 0 ? messages.length : index] = message;
  return { ...state, messages, sequence: item.sequence ?? state.sequence };
}

export function messageCommand(thread, text, uuid) {
  if (!thread?.id || !text.trim()) throw new Error("Invalid message");
  return {
    type: "message.dispatch",
    commandId: uuid(),
    messageId: uuid(),
    threadId: thread.id,
    text: text.trim(),
    attachments: [],
    createdBy: "user",
    creationSource: "mobile",
    dispatchMode: { type: thread.activeRunId ? "queue_after_active" : "start_immediately" },
  };
}
