import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";

import { startBrowserSignIn } from "./browser-sign-in.mjs";

function fakeServer(polls) {
  const calls = [];
  let hash = null;
  const fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push({ url, body });
    if (url.endsWith("/api/auth/cli-login")) {
      hash = body.verifierHash;
      return Response.json({ id: "req-0123456789abcdef", code: "ABCD-EFGH", intervalMs: 1, expiresAt: Date.now() + 60_000 }, { status: 201 });
    }
    assert.equal(createHash("sha256").update(body.verifier).digest("base64url"), hash);
    const [status, reply] = polls.shift();
    return Response.json(reply, { status });
  };
  return { fetch, calls };
}

test("opens the browser, waits for Allow, and returns the pairing page with the one-time credential", async () => {
  const server = fakeServer([[202, { state: "waiting" }], [200, { state: "allowed", credential: "omb_pair_x" }]]);
  const opened = [];
  const signIn = await startBrowserSignIn({ origin: "https://omb.example", label: "OpenMausBot desktop", fetch: server.fetch, openExternal: async (url) => void opened.push(url), sleep: async () => {} });
  assert.equal(signIn.code, "ABCD-EFGH");
  assert.equal(await signIn.finished, "https://omb.example/pair#code=omb_pair_x");
  assert.deepEqual(opened, ["https://omb.example/pair#desktop=req-0123456789abcdef"]);
  assert.equal(server.calls[0].body.deliver, "credential");
});

test("a denied sign-in fails with the server's reason", async () => {
  const server = fakeServer([[403, { state: "denied", error: "the sign-in was denied in MausBot" }]]);
  const signIn = await startBrowserSignIn({ origin: "https://omb.example", label: "x", fetch: server.fetch, openExternal: async () => {}, sleep: async () => {} });
  await assert.rejects(signIn.finished, /denied/);
});

test("a server that refuses to start says why and opens no browser", async () => {
  let opened = false;
  const fetch = async () => Response.json({ error: "a terminal sign-in starts from the openmausbot command, not a web page" }, { status: 403 });
  await assert.rejects(startBrowserSignIn({ origin: "https://omb.example", label: "x", fetch, openExternal: async () => { opened = true; } }), /not a web page/);
  assert.equal(opened, false);
});
