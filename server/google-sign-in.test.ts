import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT, type JWK } from "jose";
import { beforeAll, describe, expect, it } from "vitest";

import { createGoogleSignIn, firebaseWebConfig } from "./google-sign-in.ts";

const PROJECT = "my-maus-project";
const ENV = { OMB_FIREBASE_PROJECT_ID: PROJECT, OMB_FIREBASE_API_KEY: "AIza-test" } as NodeJS.ProcessEnv;
const ALLOW = () => ({ admins: ["owner@example.com"], members: [] });

let signer: CryptoKey;
let jwk: JWK;
let stranger: CryptoKey;

beforeAll(async () => {
  const pair = await generateKeyPair("RS256");
  signer = pair.privateKey;
  jwk = { ...(await exportJWK(pair.publicKey)), kid: "k1", alg: "RS256" };
  stranger = (await generateKeyPair("RS256")).privateKey;
});

function token(claims: Record<string, unknown> = {}, key: CryptoKey = signer) {
  const now = Math.floor(Date.now() / 1000);
  return new SignJWT({
    iss: `https://securetoken.google.com/${PROJECT}`, aud: PROJECT, sub: "uid-1", iat: now - 5, exp: now + 3600, auth_time: now - 5,
    email: "Owner@Example.com", email_verified: true, firebase: { sign_in_provider: "google.com" }, ...claims,
  })
    .setProtectedHeader({ alg: "RS256", kid: "k1" })
    .sign(key);
}

const signIn = () => createGoogleSignIn({ allow: ALLOW, env: ENV, keys: createLocalJWKSet({ keys: [jwk] }) });

describe("firebaseWebConfig", () => {
  it("needs the project and the api key, and defaults the auth domain", () => {
    expect(firebaseWebConfig({})).toBeNull();
    expect(firebaseWebConfig({ OMB_FIREBASE_PROJECT_ID: PROJECT })).toBeNull();
    expect(firebaseWebConfig(ENV)).toEqual({ apiKey: "AIza-test", authDomain: `${PROJECT}.firebaseapp.com`, projectId: PROJECT });
  });
});

describe("Google sign-in", () => {
  it("admits the allowed Google account as an admin", async () => {
    expect(await signIn().verify(await token())).toEqual({ ok: true, email: "owner@example.com", userId: "google:uid-1", scopes: ["admin", "client"] });
  });

  it("refuses any other Google account", async () => {
    expect(await signIn().verify(await token({ email: "someone@example.com" }))).toMatchObject({ ok: false, status: 403 });
  });

  it("refuses an unverified email and a sign-in that is not Google's", async () => {
    expect(await signIn().verify(await token({ email_verified: false }))).toMatchObject({ ok: false, status: 401 });
    expect(await signIn().verify(await token({ firebase: { sign_in_provider: "password" } }))).toMatchObject({ ok: false, status: 401 });
  });

  it("refuses a token signed by another key, for another project, or expired", async () => {
    expect(await signIn().verify(await token({}, stranger))).toMatchObject({ ok: false, status: 401 });
    expect(await signIn().verify(await token({ aud: "other-project" }))).toMatchObject({ ok: false, status: 401 });
    const old = Math.floor(Date.now() / 1000) - 7200;
    expect(await signIn().verify(await token({ iat: old, exp: old + 600 }))).toMatchObject({ ok: false, status: 401 });
  });

  it("refuses garbage and answers 404 when not set up", async () => {
    expect(await signIn().verify("not-a-token")).toMatchObject({ ok: false, status: 400 });
    expect(await createGoogleSignIn({ allow: ALLOW, env: {}, keys: createLocalJWKSet({ keys: [jwk] }) }).verify(await token())).toMatchObject({ ok: false, status: 404 });
  });
});
