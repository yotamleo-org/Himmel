// A second sign-in of the UI that may only look: for an agent that checks a page of the running service. Off until the operator switches it on.
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { policyFeature } from "../lib/policy.mjs";
import { readPrivateFile, writePrivateFile } from "./token-file";

type Env = Record<string, string | undefined>;
export const LOOK_MS = 5 * 60_000;
const KEY = /^[0-9a-f]{64}$/;
const VIEW = /^[a-z][\w-]*(?:\?[\w=&.%~-]*)?$/;
const lookDir = (env: Env) => join(env.HOME || homedir(), ".himmel", "state", "ui-look");
const sha = (key: string) => createHash("sha256").update(key).digest("hex");

/** What it may read. Everything that is not here is refused: the agents' conversations, their notes, and whatever starts a program for one ticket. */
const PATHS = new Set(["/api/mode", "/api/status", "/api/machines", "/api/desk", "/api/feed", "/api/projects", "/api/layers", "/api/setup", "/api/settings", "/api/settings/history",
  "/api/review-gate", "/api/api-roles", "/api/fleet-cap", "/api/vm", "/api/checks", "/api/agent-setup", "/api/health", "/api/bank", "/api/rollup", "/api/tool-health", "/api/tool-inventory", "/api/reviewers", "/api/cost", "/api/judges"]);
const STATUS_PARTS = new Set([null, "closed", "needs"]);

export const lookOn = (): boolean => policyFeature("ui_look");

/** The key is in the memory of the caller only. The file, rights 600, is named after its hash and holds the time it ends. */
export function mintLook(env: Env, now = Date.now()): { key: string; end: () => void } {
  const key = randomBytes(32).toString("hex"), dir = lookDir(env), file = join(dir, sha(key));
  writePrivateFile(file, String(now + LOOK_MS));
  for (const old of readdirSync(dir)) if (KEY.test(old) && endOf(join(dir, old)) <= now) rmSync(join(dir, old), { force: true });
  return { key, end: () => rmSync(file, { force: true }) };
}
function endOf(file: string): number {
  try { return Number(readPrivateFile(file, "look file", "delete it")); } catch { return 0; }
}
export function looks(env: Env, key: string | null, now: number, on: () => boolean): boolean {
  if (key === null || !KEY.test(key)) return false;
  const end = endOf(join(lookDir(env), sha(key)));
  return end > now && end <= now + LOOK_MS && on();
}

export function mayLook(req: Request): boolean {
  const { pathname, searchParams } = new URL(req.url);
  if (req.method !== "GET" && req.method !== "HEAD") return false;
  if (pathname === "/api/agui/fleet") return searchParams.get("part") === "chiefs";
  if (pathname === "/api/status") return STATUS_PARTS.has(searchParams.get("part"));
  return PATHS.has(pathname) && !searchParams.has("rescan");
}

/** A picture of one view of the running service, with a key of its own that ends with the picture. */
export async function picture(port: number, view: string, out: string): Promise<void> {
  const chrome = ["chromium", "chromium-browser", "google-chrome", "google-chrome-stable", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"].map((c) => Bun.which(c)).find(Boolean);
  if (!chrome) throw new Error("no Chrome or Chromium found on this computer");
  const profile = mkdtempSync(join(tmpdir(), "himmel-look-")), look = mintLook(process.env);
  const browser = spawn(chrome, ["--headless=new", "--remote-debugging-port=0", "--hide-scrollbars", `--user-data-dir=${profile}`, "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
  const gone = new Promise<void>((done) => { browser.once("close", () => done()); browser.once("error", () => done()); });
  const limit = setTimeout(() => browser.kill("SIGKILL"), 90_000);
  /** Who stops the command ends the key and the browser; what is below then fails and cleans up. */
  const stop = () => { look.end(); browser.kill(); };
  process.on("SIGINT", stop).on("SIGTERM", stop);
  try {
    const address = await new Promise<string>((ok, fail) => {
      let said = "";
      browser.stderr.on("data", (d) => { said += d; const at = /DevTools listening on (ws:\S+)/.exec(said)?.[1]; if (at) ok(at); });
      void gone.then(() => fail(new Error("the browser did not start")));
    });
    const sock = new WebSocket(address), waits = new Map<number, (v: any) => void>(), asked = new Set<string>();
    let id = 0, quietSince = Date.now(), sessionId: string | undefined;
    await new Promise<void>((ok, fail) => { sock.onopen = () => ok(); sock.onerror = () => fail(new Error("the browser does not answer")); });
    sock.onmessage = (m) => {
      const d = JSON.parse(String(m.data));
      if (d.id) { waits.get(d.id)?.(d.result ?? {}); waits.delete(d.id); }
      if (d.method === "Network.requestWillBeSent") asked.add(d.params.requestId);
      if (d.method === "Network.loadingFinished" || d.method === "Network.loadingFailed") asked.delete(d.params.requestId);
      if (d.method?.startsWith("Network.")) quietSince = Date.now();
    };
    const send = (method: string, params: object = {}) => Promise.race([
      new Promise<any>((ok) => { waits.set(++id, ok); sock.send(JSON.stringify({ id, method, params, sessionId })); }),
      gone.then(() => { throw new Error("the browser ended before the picture was there"); }),
    ]);
    /** A context of its own keeps its storage in memory, so the key is never in the browser's folder on the disk. */
    const { browserContextId } = await send("Target.createBrowserContext");
    const { targetId } = await send("Target.createTarget", { url: "about:blank", browserContextId });
    sessionId = (await send("Target.attachToTarget", { targetId, flatten: true })).sessionId;
    await send("Page.enable");
    await send("Network.enable");
    await send("Emulation.setDeviceMetricsOverride", { width: 1400, height: 900, deviceScaleFactor: 1, mobile: false });
    await send("Page.addScriptToEvaluateOnNewDocument", { source: `if (location.origin === "http://127.0.0.1:${port}") sessionStorage.setItem("himmel.fleet-token", "${look.key}")` });
    const { errorText } = await send("Page.navigate", { url: `http://127.0.0.1:${port}/#/${view}` });
    if (errorText) throw new Error(`the page does not answer: ${errorText}`);
    const from = Date.now();
    quietSince = from;
    while (!browser.killed && Date.now() - from < 60_000 && (asked.size || Date.now() - quietSince < 1_500)) await Bun.sleep(100);
    const missing = asked.size;
    const { result } = await send("Runtime.evaluate", { expression: `fetch("/api/mode", { headers: { "X-Himmel-Token": sessionStorage.getItem("himmel.fleet-token") } }).then((r) => r.status)`, awaitPromise: true });
    if (result?.value !== 200) throw new Error("the running page does not know this sign-in: it is older than the command, or the switch is off");
    if (missing) console.error(`himmelctl: ui: ${missing} answers were still missing after 60 seconds; the picture shows the page without them`);
    const { data } = await send("Page.captureScreenshot", { format: "png", captureBeyondViewport: true });
    writeFileSync(out, Buffer.from(data, "base64"));
  } finally {
    look.end();
    clearTimeout(limit);
    browser.kill();
    await gone;
    rmSync(profile, { recursive: true, force: true });
    process.off("SIGINT", stop).off("SIGTERM", stop);
  }
}

if (import.meta.main) {
  const [port, view, out] = process.argv.slice(2);
  try {
    if (!lookOn()) throw new Error("the look-only sign-in is off. The operator switches it on in their own terminal: himmelctl config set features.ui_look on");
    if (!VIEW.test(view ?? "") || !out?.endsWith(".png")) throw new Error("give the view as in the address after #/, such as 'status?view=workflow', and a .png file");
    await picture(Number(port), view, resolve(out));
    console.log(resolve(out));
  } catch (e) {
    console.error(`himmelctl: ui: ${(e as Error).message}`);
    process.exit(1);
  }
}
