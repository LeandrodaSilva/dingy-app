// @vitest-environment happy-dom
import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { afterEach, expect, it, vi } from "vitest";

import { setLocale } from "@/lib/i18n";
import { DesktopSignInPage, takeDesktopSignInFromLocation } from "./DesktopSignInPage";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;
afterEach(() => { document.body.innerHTML = ""; vi.unstubAllGlobals(); });

it("reads the desktop app's request from the link, and nothing else", () => {
  expect(takeDesktopSignInFromLocation({ hash: "#desktop=vj91mS7YRtuYxk8-I2lm4yDa&code=PD7C-VR8B" })).toEqual({ id: "vj91mS7YRtuYxk8-I2lm4yDa" });
  expect(takeDesktopSignInFromLocation({ hash: "#code=omb_pair_x" })).toBeNull();
  expect(takeDesktopSignInFromLocation({ hash: "#desktop=../../x" })).toBeNull();
});

it("offers no form for a request the desktop app did not ask", async () => {
  setLocale("en");
  vi.stubGlobal("fetch", vi.fn(async (path: string) => new Response(JSON.stringify(
    path === "/api/auth/session" ? { kind: "session", id: "s", label: "b", scopes: ["admin", "client"], expiresAt: Date.now() + 60_000 }
      : path.startsWith("/.well-known") ? { capabilities: {} }
      : { requests: [{ id: "vj91mS7YRtuYxk8-I2lm4yDa", code: "PD7C-VR8B", label: "openmausbot CLI", scopes: ["admin", "client"], desktop: false, local: false, source: "203.0.113.9", createdAt: Date.now(), expiresAt: Date.now() + 60_000 }] }), { status: 200 })));
  const host = document.createElement("div"); document.body.append(host);
  const root = createRoot(host);
  await act(async () => { root.render(createElement(DesktopSignInPage, { request: { id: "vj91mS7YRtuYxk8-I2lm4yDa" } })); });
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
  expect(document.querySelector("#desktop-code")).toBeNull();
  expect(document.querySelector("[role='alert']")).not.toBeNull();
  await act(async () => { root.unmount(); });
});

it("asks a signed-in browser to type the app's code, and Confirm sends it for that one request", async () => {
  setLocale("en");
  const fetchMock = vi.fn(async (path: string) => new Response(JSON.stringify(
    path === "/api/auth/session" ? { kind: "session", id: "s", label: "b", scopes: ["admin", "client"], expiresAt: Date.now() + 60_000 }
      : path.startsWith("/.well-known") ? { capabilities: {} }
      : path === "/api/auth/cli-login" ? { requests: [{ id: "vj91mS7YRtuYxk8-I2lm4yDa", code: "PD7C-VR8B", label: "OpenMausBot desktop on studio", scopes: ["admin", "client"], desktop: true, local: false, source: "203.0.113.9", createdAt: Date.now(), expiresAt: Date.now() + 60_000 }] }
      : { ok: true, state: "allowed" }), { status: 200 }));
  vi.stubGlobal("fetch", fetchMock);
  const host = document.createElement("div"); document.body.append(host);
  const root = createRoot(host);
  await act(async () => { root.render(createElement(DesktopSignInPage, { request: { id: "vj91mS7YRtuYxk8-I2lm4yDa" } })); });
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
  expect(document.body.textContent).not.toContain("PD7C-VR8B");
  expect(document.querySelector("[data-desktop-sign-in-from]")!.textContent).toContain("OpenMausBot desktop on studio from 203.0.113.9");
  const field = document.querySelector<HTMLInputElement>("#desktop-code")!;
  await act(async () => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!.set!.call(field, "pd7c-vr8b");
    field.dispatchEvent(new Event("input", { bubbles: true }));
  });
  const confirm = [...document.querySelectorAll("button")].find((button) => button.textContent === "Confirm")!;
  await act(async () => { confirm.click(); });
  await act(async () => { await new Promise((resolve) => setTimeout(resolve, 0)); });
  expect(fetchMock).toHaveBeenCalledWith("/api/auth/cli-login/vj91mS7YRtuYxk8-I2lm4yDa/allow", expect.objectContaining({ method: "POST", body: JSON.stringify({ code: "PD7C-VR8B", desktop: true }) }));
  expect(document.querySelector("[role='status']")!.textContent).toContain("Done");
  await act(async () => { root.unmount(); });
});
