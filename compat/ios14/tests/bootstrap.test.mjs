import * as NodeAssert from "node:assert/strict";
import * as NodeTest from "node:test";

NodeTest.test("the pairing module starts without built-in UTF-8 codecs", async () => {
  const { TextEncoder, TextDecoder } = globalThis;
  try {
    globalThis.TextEncoder = undefined;
    globalThis.TextDecoder = undefined;
    const { pairing } = await import("../protocol.mjs");
    const input = "电脑 📱";
    NodeAssert.equal(
      new globalThis.TextDecoder().decode(new globalThis.TextEncoder().encode(input)),
      input,
    );
    NodeAssert.equal(pairing("http://dev.local:3773/#token=a%2Bb").code, "a+b");
  } finally {
    globalThis.TextEncoder = TextEncoder;
    globalThis.TextDecoder = TextDecoder;
  }
});
