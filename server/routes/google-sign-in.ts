import type { IncomingMessage, ServerResponse } from "node:http";

import type { createGoogleSignIn } from "../google-signin.ts";
import { json, readBody } from "../harness/http.ts";
import { labelFromUserAgent, requestOrigin, requestSource, serializeSessionCookie } from "../request-auth.ts";
import { cookieMaxAgeSeconds, type SessionRegistry } from "../sessions.ts";

export const GOOGLE_SIGN_IN_PATH = "/api/auth/google";

export interface GoogleSignInRouteDeps {
  googleSignIn: ReturnType<typeof createGoogleSignIn> | null;
  sessions: Pick<SessionRegistry, "attemptAllowed" | "noteFailure" | "clearFailures" | "issue">;
  cookieName: string;
  environment(): unknown;
}

export async function googleSignInRoute(deps: GoogleSignInRouteDeps, req: IncomingMessage, res: ServerResponse, path: string, method: string): Promise<boolean> {
  if (method !== "POST" || path !== GOOGLE_SIGN_IN_PATH) return false;
  if (!deps.googleSignIn) {
    json(res, 404, { error: "Google sign-in is not set up on this server.", code: "google_not_set_up" });
    return true;
  }
  // JSON only: a cross-site HTML form cannot send this content type without a preflight.
  if (!/^application\/json\b/i.test(String(req.headers["content-type"] ?? ""))) {
    json(res, 415, { error: "send the sign-in request as JSON (content-type: application/json)" });
    return true;
  }
  const source = requestSource(req);
  const allowed = deps.sessions.attemptAllowed(source);
  if (!allowed.ok) {
    json(res, 429, { error: `Too many attempts. Try again in ${Math.ceil(allowed.retryAfterMs / 1000)} s.`, code: "sign_in_too_many" });
    return true;
  }
  const body = await readBody(req);
  const idToken = typeof body?.idToken === "string" ? body.idToken : "";
  const label = typeof body?.label === "string" ? body.label : "";
  const verified = await deps.googleSignIn.verify(idToken);
  if (!verified.ok) {
    deps.sessions.noteFailure(source);
    console.warn(`google sign-in refused from ${source}: ${verified.error}`);
    json(res, verified.status, { error: verified.error, code: verified.status === 403 ? "google_not_allowed" : "google_unverified" });
    return true;
  }
  deps.sessions.clearFailures(source);
  const issued = deps.sessions.issue({ label: label.trim() || labelFromUserAgent(req.headers["user-agent"]), scopes: verified.scopes, userId: verified.userId, email: verified.email });
  const secure = requestOrigin(req)?.startsWith("https://") === true;
  res.setHeader("set-cookie", serializeSessionCookie(deps.cookieName, issued.token, { secure, maxAgeSeconds: cookieMaxAgeSeconds(issued.session) }));
  json(res, 200, { session: issued.session, environment: deps.environment() });
  return true;
}
