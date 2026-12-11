// Sign-in with a Google account through Firebase Authentication: the browser signs in with Firebase and sends its ID
// token here; this server checks the token against Google's keys and its own allow-list, then issues its own session.
import { createRemoteJWKSet, jwtVerify, type JWTVerifyGetKey } from "jose";

import { allowedScopes, type SignInAllowList } from "./account-signin.ts";
import type { Scope } from "./sessions.ts";

/** The Firebase web app's public configuration, as the sign-in page needs it. None of it is secret. */
export interface GoogleSignInConfig {
  apiKey: string;
  authDomain: string;
  projectId: string;
}

// Google's documented key set for Firebase ID tokens (firebase.google.com/docs/auth/admin/verify-id-tokens).
const FIREBASE_JWKS_URL = "https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com";

export function googleSignInFromEnv(env: NodeJS.ProcessEnv = process.env): GoogleSignInConfig | null {
  const apiKey = env.OMB_FIREBASE_API_KEY?.trim();
  const projectId = env.OMB_FIREBASE_PROJECT_ID?.trim();
  if (!apiKey || !projectId) return null;
  return { apiKey, projectId, authDomain: env.OMB_FIREBASE_AUTH_DOMAIN?.trim() || `${projectId}.firebaseapp.com` };
}

export type GoogleVerification = { ok: true; email: string; userId: string; scopes: Scope[] } | { ok: false; status: 401 | 403; error: string };

export function createGoogleSignIn(options: { projectId: string; allow: () => SignInAllowList; keys?: JWTVerifyGetKey }) {
  const keys = options.keys ?? createRemoteJWKSet(new URL(FIREBASE_JWKS_URL));
  return {
    async verify(idToken: string): Promise<GoogleVerification> {
      let payload;
      try {
        ({ payload } = await jwtVerify(idToken, keys, {
          issuer: `https://securetoken.google.com/${options.projectId}`,
          audience: options.projectId,
          algorithms: ["RS256"],
        }));
      } catch {
        return { ok: false, status: 401, error: "The Google sign-in could not be confirmed. Try again." };
      }
      const firebase = payload.firebase as { sign_in_provider?: unknown } | undefined;
      const email = typeof payload.email === "string" ? payload.email.trim().toLowerCase() : "";
      if (!payload.sub || payload.email_verified !== true || firebase?.sign_in_provider !== "google.com" || !email) {
        return { ok: false, status: 401, error: "The Google sign-in could not be confirmed. Try again." };
      }
      const scopes = allowedScopes(email, options.allow());
      if (!scopes) return { ok: false, status: 403, error: `${email} may not sign in to this server.` };
      return { ok: true, email, userId: `google:${payload.sub}`, scopes };
    },
  };
}
