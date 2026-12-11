const ON = new Set(["1", "true", "on", "yes"]);

/** OMB_DIRECT_ONLY=1: this desktop reaches servers only at their own address. It starts no MausBot Cloud sign-in, relay,
 * phone companion or cloudflared tunnel. */
export const directOnly = env => typeof env.OMB_DIRECT_ONLY === "string" && ON.has(env.OMB_DIRECT_ONLY.trim().toLowerCase());

/** OMB_SERVER_URL: the one server this app opens, in place of the saved list, which stays untouched on disk. */
export function pinnedServer(env) {
  const raw = env.OMB_SERVER_URL?.trim();
  if (!raw) return null;
  const url = new URL(raw);
  if (url.protocol !== "https:" && url.protocol !== "http:") throw new Error(`OMB_SERVER_URL must be an http(s) address, not ${url.protocol}`);
  return { environments: [{ id: "pinned", name: url.host, origin: url.origin }], activeId: "pinned" };
}
