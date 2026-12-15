import { exchange, socketAddress, request, updateDetail, updateList } from "./protocol.mjs";

async function post(url, options) {
  const abort = new AbortController();
  const timeout = setTimeout(() => abort.abort(), 16000);
  try {
    return await fetch(url, {
      ...options,
      signal: abort.signal,
      method: "POST",
      redirect: "error",
    });
  } finally {
    clearTimeout(timeout);
  }
}

export async function pair({ base, code }) {
  const res = await post(base + "/oauth/token", {
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: exchange(code),
  });
  if (!res.ok) throw new Error("Pairing failed");
  const data = await res.json();
  if (data.token_type !== "Bearer" || !data.access_token) throw new Error("Missing access token");
  return {
    base,
    token: data.access_token,
    write: (data.scope || "").split(" ").includes("orchestration:operate"),
  };
}

export async function openSession(account, callbacks) {
  const options = { headers: { Authorization: "Bearer " + account.token } };
  let res = await post(account.base + "/api/auth/websocket-ticket/rpc", options);
  if (res.status === 404) res = await post(account.base + "/api/auth/websocket-ticket", options);
  if (!res.ok) throw new Error("Ticket failed");
  const socket = new WebSocket(socketAddress(account.base, (await res.json()).ticket));
  return subscribe(socket, callbacks);
}

export function subscribe(socket, { list, detail, error, confirmed }) {
  let counter = 0,
    shellId,
    detailId,
    current,
    workspace = null;
  let heartbeat,
    detailTimer,
    commandTimer,
    inFlight,
    closed = false;
  let lastResponse = Date.now();
  const send = (message) => socket.send(JSON.stringify(message));
  const call = (tag, payload) => {
    const id = String(++counter);
    send(request(id, tag, payload));
    return id;
  };
  const stop = () => {
    if (closed) return;
    closed = true;
    clearInterval(heartbeat);
    clearTimeout(detailTimer);
    clearTimeout(commandTimer);
    clearTimeout(startup);
    socket.close();
  };
  const fail = () => {
    if (closed) return;
    stop();
    error(inFlight ? "连接中断，发送结果未知，请先检查记录。" : "连接已断开，请检查电脑和网络。");
  };
  const startup = setTimeout(fail, 30000);
  socket.onopen = () => {
    if (closed) return;
    shellId = call("orchestration.subscribeShell", { requestCompletionMarker: true });
    heartbeat = setInterval(() => {
      if (Date.now() - lastResponse > 60000) return fail();
      send({ _tag: "Ping" });
    }, 12000);
  };
  socket.onclose = socket.onerror = fail;
  socket.onmessage = ({ data }) => {
    if (closed) return;
    lastResponse = Date.now();
    try {
      const parsed = JSON.parse(data);
      for (const frame of Array.isArray(parsed) ? parsed : [parsed]) {
        const id = frame.requestId;
        if (frame._tag === "Ping") send({ _tag: "Pong" });
        if (frame._tag === "Defect") return fail();
        if (frame._tag === "Exit") {
          if (id === shellId) return fail();
          if (id && id === detailId) {
            clearTimeout(detailTimer);
            detailId = null;
            detail({ ...current, failed: true });
          }
          if (id && id === inFlight) {
            inFlight = null;
            clearTimeout(commandTimer);
            confirmed(frame.exit?._tag === "Success");
          }
        }
        if (frame._tag !== "Chunk") continue;
        send({ _tag: "Ack", requestId: id });
        if (id === shellId) {
          const next = frame.values.reduce(updateList, workspace);
          if (next && next !== workspace) {
            clearTimeout(startup);
            workspace = next;
            list(next);
          }
        } else if (id && id === detailId) {
          const next = frame.values.reduce(updateDetail, current);
          if (next !== current) {
            clearTimeout(detailTimer);
            current = next;
            detail(next);
          }
        }
      }
    } catch {
      fail();
    }
  };
  return {
    stop,
    select(id) {
      if (closed || !workspace) return;
      clearTimeout(detailTimer);
      if (detailId) send({ _tag: "Interrupt", requestId: detailId });
      detailId = null;
      if (!id) return;
      current = { id, messages: null };
      detail(current);
      detailId = call("orchestration.subscribeThread", {
        threadId: id,
        acceptBoundedSnapshot: true,
        requestCompletionMarker: true,
      });
      detailTimer = setTimeout(() => {
        send({ _tag: "Interrupt", requestId: detailId });
        detailId = null;
        detail({ ...current, failed: true });
      }, 45000);
    },
    dispatch(command) {
      if (closed || inFlight || !detailId || current.id !== command.threadId || !current.messages)
        return false;
      inFlight = call("orchestration.dispatchCommand", command);
      commandTimer = setTimeout(fail, 30000);
      return true;
    },
  };
}
