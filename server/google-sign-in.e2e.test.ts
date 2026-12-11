import { spawn, type ChildProcess } from "node:child_process";
import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { removeTempDir, waitForExit } from "./testing/cleanup.ts";
import { workerPort } from "./testing/worker-port.ts";

const SERVER_DIR = dirname(fileURLToPath(import.meta.url));
const PORT = workerPort(29000, 5000);
const BASE = `http://127.0.0.1:${PORT}`;
let home: string;
let child: ChildProcess;
let stderr = "";

/** A remote browser: a proxy names the client, so the server never treats it as its loopback owner. */
const remote = { "content-type": "application/json", "x-forwarded-for": "203.0.113.7", "x-forwarded-proto": "https", host: "maus.example.test" };

beforeAll(async () => {
  home = mkdtempSync(join(tmpdir(), "omb-google-signin-"));
  mkdirSync(join(home, ".openmausbot"), { recursive: true });
  writeFileSync(join(home, ".openmausbot", "config.json"), JSON.stringify({ instances: { fixture: { driver: "google-signin-test-shadow" } } }));
  child = spawn(process.execPath, [join(SERVER_DIR, "index.ts")], {
    cwd: join(SERVER_DIR, ".."),
    env: {
      ...(process.env.PATH ? { PATH: process.env.PATH } : {}),
      HOME: home,
      USERPROFILE: home,
      OMB_PORT: String(PORT),
      OMB_WEBHOOK_PORT: String(PORT + 1),
      OMB_PUBLIC_URL: "https://maus.example.test",
      OMB_BROWSER_CONNECTION: join(home, "browser-test-connection.json"),
      OMB_SIGNIN_EMAILS: "owner@example.test",
      OMB_FIREBASE_API_KEY: "public-web-key",
      OMB_FIREBASE_PROJECT_ID: "omb-test",
      OMB_DISABLE_COMPUTERS: "1",
    },
    stdio: ["ignore", "ignore", "pipe"],
  });
  child.stderr?.on("data", (chunk) => (stderr += String(chunk)));
  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    if (await fetch(`${BASE}/api/health`).then((r) => r.ok, () => false)) return;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`server did not start: ${stderr}`);
}, 40_000);

afterAll(async () => {
  child?.kill("SIGTERM");
  if (child) await waitForExit(child);
  if (home) removeTempDir(home);
});

describe("Google sign-in on a server", () => {
  it("offers Google, with the Firebase web app's public configuration, and no emailed codes", async () => {
    const environment = await (await fetch(`${BASE}/.well-known/openmausbot/environment`, { headers: remote })).json() as { capabilities: Record<string, unknown> };
    expect(environment.capabilities.googleSignIn).toEqual({ apiKey: "public-web-key", authDomain: "omb-test.firebaseapp.com", projectId: "omb-test" });
    expect(environment.capabilities.emailSignIn).toBe(false);
    const started = await fetch(`${BASE}/api/auth/email/start`, { method: "POST", headers: remote, body: JSON.stringify({ email: "owner@example.test" }) });
    expect(started.status).toBe(404);
  });

  it("refuses a token Google did not sign, without a session", async () => {
    const res = await fetch(`${BASE}/api/auth/google`, { method: "POST", headers: remote, body: JSON.stringify({ idToken: "forged" }) });
    expect(res.status).toBe(401);
    expect(res.headers.get("set-cookie")).toBeNull();
  });

  it("refuses a form post", async () => {
    const res = await fetch(`${BASE}/api/auth/google`, { method: "POST", headers: { ...remote, "content-type": "application/x-www-form-urlencoded" }, body: "idToken=x" });
    expect(res.status).toBe(415);
  });

  it("refuses to start or show a computer", async () => {
    for (const [method, path] of [["POST", "/api/bots/b1/computer/provision"], ["GET", "/api/desktop-viewer/x"]]) {
      const res = await fetch(`${BASE}${path}`, { method, headers: remote });
      expect(res.status, path).toBe(404);
      expect(((await res.json()) as { code?: string }).code).toBe("computers_off");
    }
  });
});
