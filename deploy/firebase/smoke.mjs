import { readFileSync } from "node:fs";
import { setTimeout as wait } from "node:timers/promises";
import { pathToFileURL } from "node:url";

export async function smoke(origin) {
  const paths = new Map([["/", "index.html"], ["/pair", "index.html"], ["/rail", "rail.html"]]);
  const script = readFileSync("dist/index.html", "utf8").match(/src="(\/assets\/[^"]+\.js)"/)?.[1];
  if (!script) throw new Error("No web entry point in dist");
  paths.set(script, script.slice(1));
  for (const [path, file] of paths) {
    const url = new URL(path, origin);
    url.searchParams.set("check", String(Date.now()));
    const response = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(15000) });
    if (!response.ok || !readFileSync("dist/" + file).equals(Buffer.from(await response.arrayBuffer()))) {
      throw new Error("Unexpected response for " + path + " (HTTP " + response.status + ")");
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const origin = process.argv.includes("--emulator")
    ? "http://127.0.0.1:5000"
    : "https://" + process.env.FIREBASE_HOSTING_SITE + ".web.app";
  for (let attempt = 0; ; attempt++) {
    try {
      await smoke(origin);
      break;
    } catch (error) {
      if (attempt === 4) throw error;
      await wait(5000);
    }
  }
}
