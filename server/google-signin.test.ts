import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from "jose";
import { beforeAll, describe, expect, it } from "vitest";

import { createGoogleSignIn, googleSignInFromEnv } from "./google-signin.ts";

const PROJECT = "omb-test";
let sign: (claims: Record<string, unknown>, options?: { issuer?: string; audience?: string; expiresIn?: string }) => Promise<string>;
let otherKeyToken: string;
let signIn: ReturnType<typeof createGoogleSignIn>;

const google = { email: "owner@example.com", email_verified: true, firebase: { sign_in_provider: "google.com" } };

beforeAll(async () => {
  const { publicKey, privateKey } = await generateKeyPair("RS256");
  const jwk = { ...(await exportJWK(publicKey)), kid: "k1", alg: "RS256" };
  signIn = createGoogleSignIn({ projectId: PROJECT, allow: () => ({ admins: ["owner@example.com"], members: [] }), keys: createLocalJWKSet({ keys: [jwk] }) });
  sign = (claims, options = {}) =>
    new SignJWT(claims).setProtectedHeader({ alg: "RS256", kid: "k1" }).setSubject("uid-1").setIssuedAt()
      .setIssuer(options.issuer ?? `https://securetoken.google.com/${PROJECT}`).setAudience(options.audience ?? PROJECT)
      .setExpirationTime(options.expiresIn ?? "1h").sign(privateKey);
  const other = await generateKeyPair("RS256");
  otherKeyToken = await new SignJWT(google).setProtectedHeader({ alg: "RS256", kid: "k1" }).setSubject("uid-1")
    .setIssuer(`https://securetoken.google.com/${PROJECT}`).setAudience(PROJECT).setExpirationTime("1h").sign(other.privateKey);
});

describe("Google sign-in", () => {
  it("lets the allowed Google account in as an admin", async () => {
    expect(await signIn.verify(await sign({ ...google, email: "Owner@Example.com" }))).toEqual({ ok: true, email: "owner@example.com", userId: "google:uid-1", scopes: ["admin", "client"] });
  });

  it("refuses a Google account that is not on the list", async () => {
    expect(await signIn.verify(await sign({ ...google, email: "someone@example.com" }))).toMatchObject({ ok: false, status: 403 });
  });

  it.each([
    ["another project's token", () => sign(google, { audience: "other" })],
    ["another issuer", () => sign(google, { issuer: "https://securetoken.google.com/other" })],
    ["an expired token", () => sign(google, { expiresIn: "-1m" })],
    ["an unverified email", () => sign({ ...google, email_verified: false })],
    ["a provider other than Google", () => sign({ ...google, firebase: { sign_in_provider: "password" } })],
    ["a token signed by another key", async () => otherKeyToken],
    ["garbage", async () => "not-a-token"],
  ])("refuses %s", async (_name, token) => {
    expect(await signIn.verify(await token())).toMatchObject({ ok: false, status: 401 });
  });

  it("is set up only with both the API key and the project", () => {
    expect(googleSignInFromEnv({ OMB_FIREBASE_PROJECT_ID: "p" })).toBeNull();
    expect(googleSignInFromEnv({ OMB_FIREBASE_API_KEY: "k", OMB_FIREBASE_PROJECT_ID: "p" })).toEqual({ apiKey: "k", projectId: "p", authDomain: "p.firebaseapp.com" });
  });
});
