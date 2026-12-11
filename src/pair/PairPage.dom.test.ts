// @vitest-environment happy-dom
// A saved server's sign-in page in the app: its way back to This computer goes there on the person's click.
import { createElement } from "react";
import { flushSync } from "react-dom";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, expect, it, vi } from "vitest";

import { setLocale } from "@/lib/i18n";

vi.mock("../lib/session", async original => ({ ...await original<typeof import("../lib/session")>(), readSessionState: vi.fn().mockResolvedValue({ kind: "unauthenticated", error: "" }) }));
vi.mock("../components/DesktopWorkspaceSwitcher", () => ({ DesktopWorkspaceSwitcher: () => null }));
vi.mock("./google-popup", () => ({ googleIdToken: vi.fn().mockResolvedValue("id-token-from-google") }));
const { PairPage } = await import("./PairPage");

let host: HTMLDivElement;
let root: Root;
beforeEach(() => {
  setLocale("en");
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue({ ok: false }));
  host = document.createElement("div");
  document.body.append(host);
  root = createRoot(host);
});
afterEach(() => {
  flushSync(() => root.unmount());
  host.remove();
  delete (window as { ogb?: unknown }).ogb;
  vi.unstubAllGlobals();
});

it("the pairing page of a saved server, in the app, goes back to This computer on click", () => {
  const thisComputer = vi.fn().mockResolvedValue(undefined);
  (window as { ogb?: unknown }).ogb = { app: { version: "1", ownPage: false }, workspaces: { thisComputer } };
  flushSync(() => root.render(createElement(PairPage, { initialCode: null })));
  const back = host.querySelector<HTMLButtonElement>("[data-pair-this-computer]");
  expect(back?.textContent).toBe("Back to This computer");
  back!.click();
  expect(thisComputer).toHaveBeenCalledOnce();
});

it("a server with Google sign-in offers only Google, and hands Google's token to the server", async () => {
  const google = { apiKey: "AIza-test", authDomain: "p.firebaseapp.com", projectId: "p" };
  const fetchMock = vi.fn(async (url: string) => {
    if (url.endsWith("/.well-known/openmausbot/environment")) {
      return { ok: true, json: async () => ({ environmentId: "e", label: "maus", platform: "linux", version: "1", capabilities: { remoteSessions: true, selfUpdate: "operator", googleSignIn: google } }) };
    }
    return { ok: false, status: 403, json: async () => ({ error: "this Google account is not allowed on this server" }) };
  });
  vi.stubGlobal("fetch", fetchMock);
  flushSync(() => root.render(createElement(PairPage, { initialCode: null })));
  await vi.waitFor(() => expect(host.querySelector("[data-google-sign-in] button")).not.toBeNull());
  expect(host.querySelector("#pair-code")).toBeNull();
  host.querySelector<HTMLButtonElement>("[data-google-sign-in] button")!.click();
  await vi.waitFor(() => expect(host.textContent).toContain("this Google account is not allowed on this server"));
  const [, init] = fetchMock.mock.calls.find(([url]) => url.endsWith("/api/auth/google")) as unknown as [string, RequestInit];
  expect(JSON.parse(String(init.body))).toMatchObject({ idToken: "id-token-from-google" });
});
