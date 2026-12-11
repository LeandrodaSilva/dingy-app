import { describe, expect, it } from "vitest";

import { computersDisabled, refusedWithoutComputers } from "./computers-off.ts";

describe("computers off", () => {
  it("is on only for OMB_DISABLE_COMPUTERS=1", () => {
    expect(computersDisabled({ OMB_DISABLE_COMPUTERS: "1" })).toBe(true);
    expect(computersDisabled({ OMB_DISABLE_COMPUTERS: "0" })).toBe(false);
    expect(computersDisabled({})).toBe(false);
  });

  it.each([
    ["POST", "/api/bots/b1/computer/provision"],
    ["POST", "/api/bots/b1/computer"],
    ["POST", "/api/bots/b1/local-computer/start"],
    ["PUT", "/api/computers/vps"],
    ["POST", "/api/shared-computers/c1/poll"],
    ["POST", "/api/boat/sign-in"],
    ["GET", "/api/desktop-viewer/abc"],
  ])("refuses %s %s", (method, path) => {
    expect(refusedWithoutComputers(method, path)).toBe(true);
  });

  it.each([
    ["GET", "/api/computers/bots"],
    ["GET", "/api/bots/b1/local-computer"],
    ["POST", "/api/bots/b1/computer-notes"],
    ["POST", "/api/bots/b1/messages"],
    ["POST", "/api/box/oauth"],
    ["POST", "/api/desktop/gateway/v1/messages"],
  ])("lets %s %s through", (method, path) => {
    expect(refusedWithoutComputers(method, path)).toBe(false);
  });
});
