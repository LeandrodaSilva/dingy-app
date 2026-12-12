import { useEffect, useState } from "react";

import { CLI_LOGIN_PATH, type CliLoginWire } from "../../shared/cli-login";
import { productName } from "../lib/brand";
import { t } from "../lib/i18n";
import { serverFetch } from "../lib/relay-server";
import { googleSignIn, isConnected, readSessionState, type EnvironmentDescriptor } from "../lib/session";

const input = "mt-3 w-full rounded-md border border-hairline/40 bg-inset px-3 py-2 text-center font-mono text-[20px] tracking-[0.2em] text-ink outline-none focus:border-accent-border";
const button = "mt-5 w-full rounded-md bg-accent px-4 py-2 text-[14px] font-medium text-accent-ink disabled:opacity-50";

export interface DesktopSignInRequest { id: string }

/** The desktop app opens `/pair#desktop=<request id>` in the person's default browser. The code never rides in the link:
 * the person types the one their own desktop app shows, so a link sent by someone else signs in nothing. */
export function takeDesktopSignInFromLocation(where: Pick<Location, "hash"> = location): DesktopSignInRequest | null {
  const id = new URLSearchParams(where.hash.replace(/^#/, "")).get("desktop");
  return id && /^[\w-]{16,64}$/.test(id) ? { id } : null;
}

/** In the browser: sign in with Google if needed, then type the code the desktop app shows to sign it in. */
export function DesktopSignInPage({ request }: { request: DesktopSignInRequest }) {
  const [signedIn, setSignedIn] = useState<boolean | null>(null);
  const [google, setGoogle] = useState<EnvironmentDescriptor["capabilities"]["googleSignIn"]>();
  const [busy, setBusy] = useState(false);
  const [code, setCode] = useState("");
  const [asked, setAsked] = useState<CliLoginWire | null | undefined>(undefined);
  const [done, setDone] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    void readSessionState().then((session) => setSignedIn(isConnected(session)));
    void serverFetch("/.well-known/openmausbot/environment").then((res) => res.json() as Promise<EnvironmentDescriptor>)
      .then((environment) => setGoogle(environment.capabilities.googleSignIn), () => setGoogle(undefined));
  }, []);

  useEffect(() => {
    if (!signedIn) return;
    void serverFetch(CLI_LOGIN_PATH, { credentials: "same-origin" }).then((res) => res.json() as Promise<{ requests?: CliLoginWire[] }>)
      .then((answer) => setAsked(answer.requests?.find((one) => one.id === request.id) ?? null), () => setAsked(null));
  }, [signedIn, request.id]);

  async function signIn() {
    if (!google) return;
    setBusy(true);
    setError(null);
    const result = await googleSignIn(google, t("pair.desktop.browserLabel"));
    setBusy(false);
    if (result.ok) setSignedIn(true);
    else setError(result.error);
  }

  async function confirm() {
    setBusy(true);
    setError(null);
    const res = await serverFetch(`${CLI_LOGIN_PATH}/${encodeURIComponent(request.id)}/allow`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ code, desktop: true }), credentials: "same-origin" });
    setBusy(false);
    if (res.ok) setDone(true);
    else setError(((await res.json().catch(() => ({}))) as { error?: string }).error ?? t("pair.desktop.failed"));
  }

  return (
    <main className="flex min-h-screen items-center justify-center bg-app px-6 text-ink">
      <div className="w-full max-w-[420px]" data-desktop-sign-in>
        {done ? (
          <div role="status">
            <h1 className="text-[20px] font-semibold">{t("pair.desktop.doneTitle")}</h1>
            <p className="mt-1.5 text-[14px] leading-relaxed text-ink-secondary">{t("pair.desktop.done", { app: productName() })}</p>
          </div>
        ) : (
          <>
            <h1 className="text-[20px] font-semibold">{t("pair.desktop.title", { app: productName() })}</h1>
            {signedIn === false ? (
              <>
                <p className="mt-1.5 text-[14px] leading-relaxed text-ink-secondary">{t("pair.intro.google")}</p>
                <button type="button" className={button} disabled={busy || !google} onClick={() => void signIn()}>
                  {t(busy ? "pair.signingIn" : "pair.google")}
                </button>
              </>
            ) : signedIn && asked === undefined ? null : signedIn && !asked?.desktop ? (
              <p role="alert" className="mt-3 text-[13px] text-danger">{t("pair.desktop.failed")}</p>
            ) : signedIn ? (
              <>
                {asked ? <p data-desktop-sign-in-from className="mt-1.5 text-[13px] text-ink-secondary">{t("pair.desktop.from", { label: asked.label, source: asked.source, time: new Date(asked.createdAt).toLocaleTimeString() })}</p> : null}
                <label htmlFor="desktop-code" className="mt-1.5 block text-[14px] leading-relaxed text-ink-secondary">{t("pair.desktop.typeCode")}</label>
                <input id="desktop-code" className={input} value={code} autoFocus autoComplete="off" spellCheck={false} maxLength={9} placeholder="XXXX-XXXX"
                  onChange={(event) => setCode(event.target.value.toUpperCase())} onKeyDown={(event) => { if (event.key === "Enter" && code.trim()) void confirm(); }} />
                <button type="button" className={button} disabled={busy || !code.trim()} onClick={() => void confirm()}>{t("pair.desktop.confirm")}</button>
              </>
            ) : null}
            {error ? <p role="alert" className="mt-3 text-[13px] text-danger">{error}</p> : null}
          </>
        )}
      </div>
    </main>
  );
}
