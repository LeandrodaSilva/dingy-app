import { createRemoteJWKSet, errors, jwtVerify, type JWTVerifyGetKey } from "jose";

import { allowedScopes, type SignInAllowList } from "./account-signin.ts";
import type { Scope } from "./sessions.ts";

/** The Firebase web app this server's /pair page signs in with. Public by design: Firebase's apiKey only names the project. */
export interface FirebaseWebConfig {
  apiKey: string;
  authDomain: string;
  projectId: string;
}

/** `OMB_FIREBASE_PROJECT_ID` and `OMB_FIREBASE_API_KEY` turn Google sign-in on; `OMB_FIREBASE_AUTH_DOMAIN` defaults to the
 * project's own `<project>.firebaseapp.com`. */
export function firebaseWebConfig(env: NodeJS.ProcessEnv = process.env): FirebaseWebConfig | null {
  const projectId = env.OMB_FIREBASE_PROJECT_ID?.trim();
  const apiKey = env.OMB_FIREBASE_API_KEY?.trim();
  if (!projectId || !apiKey || !/^[a-z0-9-]{4,40}$/.test(projectId)) return null;
  const authDomain = env.OMB_FIREBASE_AUTH_DOMAIN?.trim() || `${projectId}.firebaseapp.com`;
  return { apiKey, authDomain, projectId };
}

/** Google publishes the keys that sign Firebase ID tokens here. */
export const FIREBASE_JWKS_URL = "https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com";

export type GoogleSignInResult =
  | { ok: true; email: string; userId: string; scopes: Scope[] }
  | { ok: false; status: number; error: string };

export interface GoogleSignIn {
  config(): FirebaseWebConfig | null;
  verify(idToken: string): Promise<GoogleSignInResult>;
}

export function createGoogleSignIn(options: {
  allow: () => SignInAllowList;
  env?: NodeJS.ProcessEnv;
  keys?: JWTVerifyGetKey;
  now?: () => number;
}): GoogleSignIn {
  const config = firebaseWebConfig(options.env);
  const keys = options.keys ?? createRemoteJWKSet(new URL(FIREBASE_JWKS_URL));
  const refuse = (status: number, error: string): GoogleSignInResult => ({ ok: false, status, error });

  return {
    config: () => config,
    async verify(idToken) {
      if (!config) return refuse(404, "Google sign-in is not set up on this server");
      if (typeof idToken !== "string" || idToken.split(".").length !== 3) return refuse(400, "malformed Google sign-in token");
      let claims: Record<string, unknown>;
      try {
        ({ payload: claims } = await jwtVerify(idToken, keys, {
          algorithms: ["RS256"],
          audience: config.projectId,
          issuer: `https://securetoken.google.com/${config.projectId}`,
          clockTolerance: 60,
          requiredClaims: ["sub", "iat", "exp", "auth_time"],
          ...(options.now ? { currentDate: new Date(options.now()) } : {}),
        }));
      } catch (error) {
        if (error instanceof errors.JWTExpired) return refuse(401, "Google sign-in has expired; sign in again");
        if (error instanceof errors.JOSEError && !(error instanceof errors.JWKSTimeout)) return refuse(401, "Google sign-in token was refused");
        return refuse(502, `could not reach Google to check the sign-in (${error instanceof Error ? error.message : String(error)})`);
      }
      if (typeof claims.sub !== "string" || !claims.sub) return refuse(401, "Google sign-in token names no user");
      const authTime = claims.auth_time;
      if (typeof authTime !== "number" || authTime * 1000 > (options.now?.() ?? Date.now()) + 60_000) return refuse(401, "Google sign-in token is not valid yet");
      const provider = (claims.firebase as Record<string, unknown> | undefined)?.sign_in_provider;
      if (provider !== "google.com") return refuse(401, "only a Google account may sign in here");
      if (typeof claims.email !== "string" || claims.email_verified !== true) return refuse(401, "this Google account has no verified email");

      const email = claims.email.trim().toLowerCase();
      const scopes = allowedScopes(email, options.allow());
      if (!scopes) return refuse(403, "this Google account is not allowed on this server");
      return { ok: true, email, userId: `google:${claims.sub}`, scopes };
    },
  };
}
