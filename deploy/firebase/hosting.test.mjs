import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { checkAccess } from "./check-access.mjs";
import { checkBundle, hostingConfig } from "./hosting.mjs";

const target = { GCP_PROJECT: "demo-project", FIREBASE_HOSTING_SITE: "demo-site", ACCESS_TOKEN: "fixture" };

test("only deploys Hosting and routes the API before the SPA without pinning a Cloud Run revision", () => {
  const config = hostingConfig({ ...target, GCP_REGION: "us-east1" });
  assert.deepEqual(Object.keys(config), ["hosting"]);
  assert.equal(config.hosting.site, target.FIREBASE_HOSTING_SITE);
  assert.equal(config.hosting.public, "dist");
  const routes = config.hosting.rewrites;
  assert.deepEqual(routes.map(r => r.source), ["/api{,/**}", "/.well-known/openmausbot/**", "/hooks{,/**}", "/rail", "**"]);
  for (const entry of routes.slice(0, 3)) assert.deepEqual(entry.run, { region: "us-east1", serviceId: "omb" });
  assert.equal(routes.at(-1).destination, "/index.html");
  assert.throws(() => hostingConfig({ FIREBASE_HOSTING_SITE: "../wrong" }));
  assert.throws(() => hostingConfig({ ...target, GCP_REGION: "us/1" }));
});

test("rejects missing chunks and credential files in the artifact", t => {
  const root = mkdtempSync(join(tmpdir(), "dingy-hosting-"));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, "assets"));
  for (const name of ["index.html", "rail.html"]) writeFileSync(join(root, name), '<script src="/assets/index.js"></script>');
  assert.throws(() => checkBundle(root), /Incomplete/);
  writeFileSync(join(root, "assets/index.js"), "export {}");
  checkBundle(root);
  writeFileSync(join(root, "gha-creds-abc.json"), "{}");
  assert.throws(() => checkBundle(root), /Unexpected/);
});

test("checks permissions and site without publishing", async () => {
  const calls = [];
  await checkAccess(target, async (url, init) => {
    calls.push(url);
    assert.equal(init.headers.Authorization, "Bearer fixture");
    assert.equal(init.redirect, "error");
    if (url.endsWith(":testIamPermissions")) return Response.json(JSON.parse(init.body));
    assert.equal(init.method ?? "GET", "GET");
    return Response.json({ defaultUrl: "https://demo-site.web.app" });
  });
  assert.equal(calls.length, 2);
  assert.equal(calls[1], "https://firebasehosting.googleapis.com/v1beta1/projects/demo-project/sites/demo-site");
});

test("fails closed for incomplete credentials, missing write access or a mismatched site", async () => {
  await assert.rejects(checkAccess({}, () => assert.fail()), /Missing project/);
  await assert.rejects(checkAccess(target, async () => new Response(null, { status: 403 })), /403/);
  await assert.rejects(checkAccess(target, async () => Response.json({ permissions: [] })), /firebasehosting.sites.update/);
  await assert.rejects(checkAccess(target, async (_, init) => Response.json(init.body ? JSON.parse(init.body) : { defaultUrl: "https://other.web.app" })), /different site/);
});

test("verification discovers a single site but publishing requires an explicit destination", async () => {
  const env = { ...target, FIREBASE_HOSTING_SITE: "" };
  const request = async (url, init) => {
    if (init.body) return Response.json(JSON.parse(init.body));
    if (url.endsWith("/sites")) return Response.json({ sites: [{ name: "projects/42/sites/demo-site" }] });
    return Response.json({ defaultUrl: "https://demo-site.web.app" });
  };
  assert.equal(await checkAccess(env, request), "demo-site");
  await assert.rejects(checkAccess({ ...env, PUBLISH: "true" }, () => assert.fail()), /explicit/);
  assert.equal(await checkAccess({ ...target, PUBLISH: "true" }, request), "demo-site");
});

test("verification refuses empty, ambiguous or incomplete site listings", async () => {
  for (const listing of [{}, { sites: [{}, {}] }, { sites: [{}], nextPageToken: "more" }]) {
    await assert.rejects(checkAccess({ ...target, FIREBASE_HOSTING_SITE: "" }, async (_, init) =>
      Response.json(init.body ? JSON.parse(init.body) : listing)), /No Hosting sites|Multiple sites/);
  }
});
