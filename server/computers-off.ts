// OMB_DISABLE_COMPUTERS=1: a server with no computers at all (no computer use, cloud or local VM, remote desktop or
// lent computer), for a host that cannot run them.

export const computersDisabled = (env: NodeJS.ProcessEnv = process.env): boolean => env.OMB_DISABLE_COMPUTERS === "1";

const COMPUTER_PREFIXES = [
  "/api/computers/", "/api/team-computers", "/api/local-computer", "/api/shared-computers", "/api/boat/",
  "/api/desktop-viewer/", "/api/desktop/shared-computer-control", "/api/internal/computer/journal",
];
const BOT_COMPUTER = /^\/api\/bots\/[^/]+\/(?:computer|local-computer)(?:\/|$)/;

/** Whether a request is refused while computers are off: every change or control of a computer, and the desktop
 * viewer. Reads stay, and answer that there is none, so the pages that list computers still load. */
export function refusedWithoutComputers(method: string, path: string): boolean {
  if (path.startsWith("/api/desktop-viewer/")) return true;
  return method !== "GET" && (COMPUTER_PREFIXES.some((prefix) => path.startsWith(prefix)) || BOT_COMPUTER.test(path));
}
