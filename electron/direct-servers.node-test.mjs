import assert from "node:assert/strict";
import test from "node:test";
import { directOnly, pinnedServer } from "./direct-servers.mjs";

test("OMB_DIRECT_ONLY turns on only with an on value", () => {
  for (const value of ["1", "true", " ON ", "yes"]) assert.equal(directOnly({ OMB_DIRECT_ONLY: value }), true);
  for (const value of [undefined, "", "0", "false", "maybe"]) assert.equal(directOnly({ OMB_DIRECT_ONLY: value }), false);
});

test("OMB_SERVER_URL makes its origin the one active server", () => {
  assert.deepEqual(pinnedServer({ OMB_SERVER_URL: " https://omb.example.run.app/pair?x=1 " }), {
    environments: [{ id: "pinned", name: "omb.example.run.app", origin: "https://omb.example.run.app" }], activeId: "pinned",
  });
  assert.equal(pinnedServer({}), null);
  assert.throws(() => pinnedServer({ OMB_SERVER_URL: "file:///etc/passwd" }), /http\(s\)/);
});
