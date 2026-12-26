import { pathToFileURL } from "node:url";
import { hostingConfig } from "./hosting.mjs";

export async function checkAccess({ GCP_PROJECT: project, FIREBASE_HOSTING_SITE: configured, ACCESS_TOKEN: token, PUBLISH: publish }, request = fetch) {
  if (!project || !token) throw new Error("Missing project or Google access token");
  if (!configured && publish === "true") throw new Error("Publishing requires an explicit FIREBASE_HOSTING_SITE");
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
  const permissions = ["firebase.projects.get", "firebasehosting.sites.get", "firebasehosting.sites.update"];
  const iam = await request("https://cloudresourcemanager.googleapis.com/v1/projects/" + encodeURIComponent(project) + ":testIamPermissions", {
    method: "POST", headers, body: JSON.stringify({ permissions }), redirect: "error",
  });
  if (!iam.ok) throw new Error("Google IAM check failed (HTTP " + iam.status + ")");
  const granted = (await iam.json()).permissions ?? [];
  const missing = permissions.filter(permission => !granted.includes(permission));
  if (missing.length) throw new Error("Missing Firebase permissions: " + missing.join(", "));
  const base = "https://firebasehosting.googleapis.com/v1beta1/projects/" + encodeURIComponent(project) + "/sites";
  let site = configured;
  if (!site) {
    const response = await request(base, { headers, redirect: "error" });
    if (!response.ok) throw new Error("Cannot list Hosting sites (HTTP " + response.status + ")");
    const { sites = [], nextPageToken } = await response.json();
    if (!sites.length) throw new Error("No Hosting sites found. Initialize Firebase Hosting for this project.");
    if (sites.length !== 1 || nextPageToken) throw new Error("Multiple sites found. Set FIREBASE_HOSTING_SITE to verify the intended site.");
    site = sites[0].name?.split("/").at(-1);
  }
  hostingConfig({ FIREBASE_HOSTING_SITE: site });
  const target = await request(base + "/" + encodeURIComponent(site), {
    headers, redirect: "error",
  });
  if (!target.ok) throw new Error("Cannot access Firebase Hosting site (HTTP " + target.status + ")");
  if ((await target.json()).defaultUrl !== "https://" + site + ".web.app") throw new Error("Firebase returned a different site");
  return site;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) console.log(await checkAccess(process.env));
