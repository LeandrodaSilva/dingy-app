import { createHash, randomBytes } from "node:crypto";

import { pairingPageUrl } from "./server-address.mjs";

const CLI_LOGIN_PATH = "/api/auth/cli-login";

/**
 * Signs this app in to a server through the person's default browser, where their Google account is usually signed in
 * already. The app asks the server for a sign-in it alone can collect (it keeps the verifier), the person types the code
 * this app shows into that page, and the app opens the server's pairing page with the one-time credential it collects.
 * `fetch` must be Node's: the server refuses this request from a web page.
 */
export async function startBrowserSignIn({ origin, label, fetch, openExternal, sleep = ms => new Promise(resolve => setTimeout(resolve, ms)) }) {
  const verifier = randomBytes(32).toString("base64url");
  const verifierHash = createHash("sha256").update(verifier).digest("base64url");
  const post = (path, body) => fetch(`${origin}${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
  const started = await post(CLI_LOGIN_PATH, { label, verifierHash, deliver: "credential" });
  const ask = await started.json().catch(() => ({}));
  if (started.status !== 201) throw new Error(ask.error ?? `the server refused the sign-in (${started.status})`);
  await openExternal(`${origin}/pair#${new URLSearchParams({ desktop: ask.id })}`);
  const finished = (async () => {
    while (Date.now() < ask.expiresAt) {
      await sleep(ask.intervalMs ?? 1_000);
      const polled = await post(`${CLI_LOGIN_PATH}/${ask.id}`, { verifier });
      const body = await polled.json().catch(() => ({}));
      if (polled.status === 202) continue;
      if (polled.status === 200 && typeof body.credential === "string") return pairingPageUrl(origin, body.credential);
      throw new Error(body.error ?? `the sign-in ended (${polled.status})`);
    }
    throw new Error("the sign-in waited ten minutes and ended");
  })();
  return { code: ask.code, finished };
}

/** The `auth:browser-sign-in` channel: a saved server's sign-in page (never this computer's own) starts it and gets the code
 * to show; main opens the pairing page when the person confirms in the browser. */
export function installBrowserSignIn({ ipcMain, guard, localOrigin, label, openExternal, signedIn, failed, fetch = globalThis.fetch }) {
  ipcMain.handle("auth:browser-sign-in", guard(async (event) => {
    const origin = new URL(event.senderFrame.url).origin;
    if (origin === localOrigin()) throw new Error("This computer needs no sign-in.");
    const signIn = await startBrowserSignIn({ origin, label: label(), fetch, openExternal });
    signIn.finished.then(signedIn, failed);
    return { code: signIn.code };
  }));
}
