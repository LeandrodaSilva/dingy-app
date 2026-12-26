import { existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

export function hostingConfig({ FIREBASE_HOSTING_SITE: site, GCP_REGION, OMB_SERVICE }) {
  const region = GCP_REGION || "us-central1";
  const serviceId = OMB_SERVICE || "omb";
  if (!/^[a-z0-9][a-z0-9-]{0,28}[a-z0-9]$/.test(site ?? "")) throw new Error("Invalid FIREBASE_HOSTING_SITE");
  if (!/^[a-z]+-[a-z]+[0-9]+$/.test(region)) throw new Error("Invalid GCP_REGION");
  if (!/^[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(serviceId)) throw new Error("Invalid OMB_SERVICE");
  const run = { serviceId, region };
  return {
    hosting: {
      site,
      public: "dist",
      ignore: ["**/.*", "**/node_modules/**"],
      headers: [
        { source: "**", headers: [
          { key: "Content-Security-Policy", value: "frame-ancestors 'none'" },
          { key: "X-Frame-Options", value: "DENY" },
          { key: "Referrer-Policy", value: "no-referrer" },
        ] },
        { source: "/assets/**", headers: [{ key: "Cache-Control", value: "public,max-age=31536000,immutable" }] },
        { source: "!/assets/**", headers: [{ key: "Cache-Control", value: "private,no-store" }] },
      ],
      rewrites: [
        { source: "/api{,/**}", run },
        { source: "/.well-known/openmausbot/**", run },
        { source: "/hooks{,/**}", run },
        { source: "/rail", destination: "/rail.html" },
        { source: "**", destination: "/index.html" },
      ],
    },
  };
}

export function checkBundle(dir) {
  for (const file of readdirSync(dir, { recursive: true, withFileTypes: true })) {
    if (file.isSymbolicLink() || file.name.startsWith(".") || /^(?:api|hooks|__|node_modules|gha-creds-.*\.json)$/i.test(file.name)) {
      throw new Error("Unexpected Hosting file: " + file.name);
    }
  }
  for (const page of ["index.html", "rail.html"]) {
    const html = readFileSync(join(dir, page), "utf8");
    const assets = [...html.matchAll(/(?:href|src)="(\/assets\/[^"]+)"/g)].map(match => match[1]);
    if (!assets.some(asset => asset.endsWith(".js")) || assets.some(asset => !existsSync(join(dir, asset)))) {
      throw new Error("Incomplete web build: " + page);
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  checkBundle("dist");
  writeFileSync("firebase.json", JSON.stringify(hostingConfig(process.env), null, 2) + "\n");
}
