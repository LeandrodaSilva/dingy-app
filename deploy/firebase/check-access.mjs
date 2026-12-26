import { pathToFileURL } from "node:url";

export async function checkAccess({ GCP_PROJECT: project, FIREBASE_HOSTING_SITE: site, ACCESS_TOKEN: token }, request = fetch) {
  if (!project || !site || !token) throw new Error("Missing project, site or Google access token");
  const headers = { Authorization: "Bearer " + token, "Content-Type": "application/json" };
  const permissions = ["firebase.projects.get", "firebasehosting.sites.get", "firebasehosting.sites.update"];
  const iam = await request("https://cloudresourcemanager.googleapis.com/v1/projects/" + encodeURIComponent(project) + ":testIamPermissions", {
    method: "POST", headers, body: JSON.stringify({ permissions }), redirect: "error",
  });
  if (!iam.ok) throw new Error("Google IAM check failed (HTTP " + iam.status + ")");
  const granted = (await iam.json()).permissions ?? [];
  const missing = permissions.filter(permission => !granted.includes(permission));
  if (missing.length) throw new Error("Missing Firebase permissions: " + missing.join(", "));
  const target = await request("https://firebasehosting.googleapis.com/v1beta1/projects/" + encodeURIComponent(project) + "/sites/" + encodeURIComponent(site), {
    headers, redirect: "error",
  });
  if (!target.ok) throw new Error("Cannot access Firebase Hosting site (HTTP " + target.status + ")");
  if ((await target.json()).defaultUrl !== "https://" + site + ".web.app") throw new Error("Firebase returned a different site");
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await checkAccess(process.env);
