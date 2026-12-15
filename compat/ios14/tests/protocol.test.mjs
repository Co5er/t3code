import * as NodeTest from "node:test";
import { subscribe } from "../connection.mjs";
import * as NodeAssert from "node:assert/strict";
const { test } = NodeTest;
const assert = NodeAssert;
import {
  pairing,
  exchange,
  socketAddress,
  request,
  updateList,
  threadGroups,
  updateDetail,
  messageCommand,
} from "../protocol.mjs";

test("desktop QR, hosted links and private network bootstrap never put the token in the base URL", () => {
  const link = "https://app.t3.codes/pair?host=http%3A%2F%2Fdev.local%3A3773#token=a%2Bb";
  const raw = "t3code://pair?pairingUrl=" + encodeURIComponent(link);
  const target = pairing(raw);
  assert.deepEqual(target, { base: "http://dev.local:3773", code: "a+b" });
  assert.equal(new URLSearchParams(exchange(target.code)).get("subject_token"), "a+b");
  assert.equal(pairing("http://192.168.2.1:3773/#token=test").code, "test");
  assert.throws(() => pairing("http://example.org/#token=test"));
  assert.throws(() => pairing("https://login:pw@example.org/#token=test"));
  assert.throws(() => pairing("https://example.org"));
  const ws = new URL(socketAddress("https://host.test", "a&b"));
  assert.equal(ws.protocol, "wss:");
  assert.equal(ws.searchParams.get("wsTicket"), "a&b");
  assert.equal(ws.searchParams.get("orchestrationProtocol"), "2");
  assert.throws(() => socketAddress("https://host.test", ""));
});

test("a partial repository snapshot preserves the list, archival removes only that thread", () => {
  const first = { id: "one", projectId: "p", latestUserMessageAt: "2025-01-01T12:00:00Z" };
  const second = { ...first, id: "two", latestUserMessageAt: "2025-01-02T12:00:00Z" };
  const state = updateList(null, {
    kind: "snapshot",
    snapshot: {
      projects: [{ id: "p", title: "Alpha" }],
      threads: [first, second, { id: "old", archivedAt: "date" }],
    },
  });
  assert.deepEqual(threadGroups(state)[0].data, [second, first]);
  assert.equal(
    updateList(state, {
      kind: "snapshot",
      resolvedRepositoryIdentityRoots: [],
      snapshot: { projects: [], threads: [] },
    }),
    state,
  );
  assert.deepEqual(
    updateList(state, { kind: "thread.updated", location: "archive", thread: first }).threads,
    [second],
  );
});

test("a streamed replacement edits one row and old frames cannot rewind it", () => {
  const empty = { id: "a", messages: null };
  const snapshot = {
    kind: "snapshot",
    snapshotSequence: 7,
    projection: { thread: { id: "a" }, messages: [{ id: "m", text: "first" }] },
  };
  assert.equal(updateDetail({ ...empty, id: "b" }, snapshot).messages, null);
  const event = {
    kind: "event",
    sequence: 9,
    event: { type: "message.updated", payload: { id: "m", threadId: "a", text: "complete" } },
  };
  const after = updateDetail(updateDetail(empty, snapshot), event);
  assert.equal(after.messages.length, 1);
  assert.equal(after.messages[0].text, "complete");
  assert.equal(updateDetail(after, { ...event, sequence: 8 }), after);
});

test("messages queue behind a running task and IDs cannot collide", () => {
  let n = 0;
  const payload = messageCommand({ id: "a", activeRunId: "running" }, " hello ", () => String(++n));
  assert.equal(payload.dispatchMode.type, "queue_after_active");
  assert.notEqual(payload.commandId, payload.messageId);
  assert.equal(request("1", "orchestration.dispatchCommand", payload).payload.text, "hello");
  assert.throws(() => messageCommand({ id: "a" }, " ", () => "unused"));
});

test("switching threads interrupts the old subscription, late chunks are acknowledged and ignored", () => {
  const sent = [];
  const displayed = [];
  const confirmations = [];
  const socket = { send: (frame) => sent.push(JSON.parse(frame)), close: () => {} };
  const session = subscribe(socket, {
    list() {},
    detail: (row) => displayed.push(row),
    error: assert.fail,
    confirmed: (ok) => confirmations.push(ok),
  });
  const emit = (event) => socket.onmessage({ data: JSON.stringify(event) });
  const chunk = (id, value) => emit({ _tag: "Chunk", requestId: id, values: [value] });
  const snapshot = (id) => ({ kind: "snapshot", projection: { thread: { id }, messages: [] } });
  try {
    socket.onopen();
    chunk(sent[0].id, { kind: "snapshot", snapshot: { threads: [], projects: [] } });
    session.select("a");
    const old = sent.at(-1).id;
    session.select("b");
    assert.deepEqual(sent.at(-2), { _tag: "Interrupt", requestId: old });
    const next = sent.at(-1).id;
    chunk(old, snapshot("a"));
    assert.deepEqual(sent.at(-1), { _tag: "Ack", requestId: old });
    assert.equal(displayed.at(-1).id, "b");
    assert.equal(displayed.at(-1).messages, null);
    chunk(next, snapshot("b"));
    assert.equal(session.dispatch({ threadId: "a" }), false);
    assert.equal(session.dispatch({ threadId: "b" }), true);
    assert.equal(session.dispatch({ threadId: "b" }), false);
    emit({ _tag: "Exit", requestId: sent.at(-1).id, exit: { _tag: "Success" } });
    assert.deepEqual(confirmations, [true]);
    session.stop();
    chunk(next, snapshot("b"));
    assert.equal(displayed.length, 3);
  } finally {
    session.stop();
  }
});
