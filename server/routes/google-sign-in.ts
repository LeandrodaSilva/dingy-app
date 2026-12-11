import type { IncomingMessage, ServerResponse } from "node:http";

import type { GoogleSignIn } from "../google-sign-in.ts";
import { json, readBody } from "../harness/http.ts";
import { labelFromUserAgent, requestOrigin, requestSource, serializeSessionCookie } from "../request-auth.ts";
import { cookieMaxAgeSeconds, type SessionRegistry } from "../sessions.ts";

export const GOOGLE_SIGN_IN_PATH = "/api/auth/google";

export interface GoogleSignInRouteDeps {
  googleSignIn: GoogleSignIn;
  sessions: Pick<SessionRegistry, "attemptAllowed" | "noteFailure" | "clearFailures" | "issue">;
  cookieName: string;
  environment(): unknown;
}

export async function googleSignInRoute(deps: GoogleSignInRouteDeps, req: IncomingMessage, res: ServerResponse, path: string, method: string): Promise<boolean> {
  if (method !== "POST" || path !== GOOGLE_SIGN_IN_PATH) return false;
  // Security: JSON only, so a cross-site form cannot post here without a CORS preflight this server never grants.
  if (!/^application\/json\b/i.test(String(req.headers["content-type"] ?? ""))) {
    json(res, 415, { error: "send the sign-in request as JSON (content-type: application/json)" });
    return true;
  }
  const { googleSignIn, sessions } = deps;
  if (!googleSignIn.config()) {
    json(res, 404, { error: "Google sign-in is not set up on this server" });
    return true;
  }
  const source = requestSource(req);
  const allowed = sessions.attemptAllowed(source);
  if (!allowed.ok) {
    json(res, 429, { error: `too many failed sign-in attempts from your address; try again in ${Math.ceil(allowed.retryAfterMs / 1000)}s` });
    return true;
  }
  const body = await readBody(req);
  const idToken = typeof body?.idToken === "string" ? body.idToken : "";
  const label = typeof body?.label === "string" ? body.label : "";
  const verified = await googleSignIn.verify(idToken);
  if (!verified.ok) {
    if (verified.status === 401 || verified.status === 403) sessions.noteFailure(source);
    console.warn(`Google sign-in refused from ${source}: ${verified.error}`);
    json(res, verified.status, { error: verified.error });
    return true;
  }
  sessions.clearFailures(source);
  const issued = sessions.issue({ label: label.trim() || labelFromUserAgent(req.headers["user-agent"]), scopes: verified.scopes, userId: verified.userId, email: verified.email });
  const secure = requestOrigin(req)?.startsWith("https://") === true;
  res.setHeader("set-cookie", serializeSessionCookie(deps.cookieName, issued.token, { secure, maxAgeSeconds: cookieMaxAgeSeconds(issued.session) }));
  json(res, 200, { session: issued.session, environment: deps.environment() });
  return true;
}
