// `himmelctl ui` — config UI server.
// Loopback only (hostname hard-coded), per-launch token on /api/*, Host check,
// feed shelled from `himmelctl report --json` (execFile, no shell) and redacted.
import { execFile, execFileSync, spawn } from "node:child_process";
import { accessSync, constants as fsConstants, existsSync, lstatSync, readdirSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { createHash } from "node:crypto";
import { promisify } from "node:util";
import { gzip } from "node:zlib";
import { lstat, stat } from "node:fs/promises";
import { basename, dirname, extname, join, resolve } from "node:path";
import { scrubProviderKeys } from "./scrub-provider-keys";
import { redact, redactDeep, envValues } from "../himmelctl/lib/redact.js";
import { parseDotEnv } from "../himmelctl/lib/probes.js";
import { keyringNames, keyringProjects, resolveSecretsAsync } from "../lib/resolve-secrets.mjs";
import secretsManifest from "../himmelctl/lib/secrets-manifest.json";
import { STEPS, createSteps, type Step } from "./steps";
import { SettingsError, historyOf, ownFile, ownOf, readPlaces, reasonOf, rowsOf, type Saved } from "./settings";
import { ActionError, buildTable, loadRegistries, resolveAction, type Resolved } from "./actions";
// @ts-ignore plain browser ES module, no types
import { shellLine } from "./public/render.js";
import { acquireLock, groupAlive, lockLive, runChild, type Busy, type Lock } from "./lock";
import { readFreshness, recordUiBuild } from "./freshness";
import { readBank, readDesk, readMode, readMonitoring, readPromptCache, readStateHealth } from "./health-sources";
import { readRagEvalRows } from "./rag-eval";
import { lookOn, looks, mayLook } from "./look";
import { createMask } from "./mask";
import { readQuota } from "./quota-sources";
import { givenPaths, isProtected, loadFeed, readProjects, saveFeed, summarize, wholeFeed } from "./projects";
import { appendAudit } from "./audit";
import { journalStream, resolveJournal, resolveJournals } from "./agui/sse";
import { procRootOf, readChiefs, readFleet, t3StoreFile, type Chiefs, type Fleet } from "./agui/fleet";
import { sessionFiles } from "./agui/journal-merge";
import { readRollupWithJob } from "./rollup";
import { readCostAsync } from "./cost";
import { chiefPresent, layersOf } from "./layers";
import { readChecks } from "./checks";
import { machinesReader } from "./machines";
import { Database } from "bun:sqlite";
import { judgesFilesStamp, judgesT3Stamp, readFaults, readJudgePaper, readJudges, spawnJudges, type JudgesRead } from "./judges";
import { judgesDbFile, stateDbJudgesWatermark } from "../state/verdicts.mjs";
import { t3File } from "./t3-tool-health";
import { UnknownVersion } from "./status-model";
import { keptStatus } from "./status-kept";
import { createStatusReader, noPaths, operatorViewOn } from "./status-reader";
import { readStartCauses } from "./start-causes";
import { readStart } from "./status-start";
import { readFollow } from "./status-follow";
import type { StatusModel } from "./status-types";
import { toolHealthRunner } from "./tool-health-runner";
import { readReviewers } from "./reviewers";
import { answeredInventory } from "./tool-inventory";
import { scanAgentSetup } from "./agent-setup-scan";
import { findDoc, readBoardFile, readSectionsFile, scrub, validName } from "./agui/board";
import { fileInside } from "./inside";
import { sectionsPathOf } from "../handover/chief-kit/board-section.mjs";
import { listFolders, withFolders } from "./folders";
import { readOrCreateToken, readPrivateFile } from "./token-file";
import { jiraCopy, mergedSettings, settingsEnv } from "./tracker-sources";
import { trackerKind } from "./status-tracker";
import { jiraBin, readHistory } from "./ticket-history";
import { readVm, writeVm } from "./vm-config";
import { writeProtected } from "./protected-config";
import { forgetTest, keyList, keyTest, lostKeys, vaultConnect } from "./keys";
import { readGate, writeGate } from "./review-gate";
import { readRoles, saveRoles } from "./api-roles-settings";
import { readConfLayers } from "./conf-layers";
import { envFileOf, readCap, writeCap } from "./fleet-cap";
import { telegramGroupWrite } from "./telegram-groups";
import * as operatorGate from "../himmelctl/lib/operator-gate.js";
import * as secretStore from "../himmelctl/lib/secret-store.js";
import * as behaviourConfig from "../himmelctl/lib/behaviour-config.js";
import { keptKey, projectJira, siteOf } from "../jira/src/project-jira";
import { accountCreate, projectKeyName, remoteSetup, secretWrite, keyWrite, setupState, verifyDoctor, type SecretResult } from "./setup";
import { clearedCookie, createAuth, sessionCookie, writeLogin } from "./login";

const LOOPBACK = "127.0.0.1";
const DEFAULT_IDLE_MS = 30 * 60 * 1000;
const FEED_TIMEOUT_MS = 300_000;
const FEED_WAIT_MS = 8_000;
const FEED_CACHE_MS = 900_000, FEED_RETRY_MS = 300_000, FEED_TURN_MS = 1_000;
const FLEET_TTL_MS = 3_000, FLEET_MAX_AGE_MS = 30_000, FLEET_REST_PER_BUILD = 4, SNAPSHOTS_KEPT = 16, LOOKUP_TTL_MS = 5 * 60_000, LOOKUPS_KEPT = 2_000;
const LITERALS_TTL_MS = 5_000;
const SETTINGS_TIMEOUT_MS = 60_000;
const POSTS = new Set(["/api/settings", "/api/step/preview", "/api/step/run", "/api/preview", "/api/run", "/api/vm", "/api/config/protected", "/api/config/key", "/api/keys/test", "/api/keys/connect", "/api/review-gate", "/api/api-roles", "/api/fleet-cap", "/api/setup/secret", "/api/setup/account", "/api/setup/telegram-group", "/api/setup/verify"]);
const LITERALS_WAIT_MS = 1_500;
/** So long a page without content waits for the fresh Status before it gets the last known one. */
const LAST_KNOWN_AFTER_MS = 300;
/** Whether it is finished before the last known answer is given instead. */
const soon = (p: Promise<unknown>): Promise<boolean> => Promise.race([p.then(() => true, () => true), new Promise<boolean>((r) => { setTimeout(() => r(false), LAST_KNOWN_AFTER_MS); })]);
/** No source of Cost or Tool health failed or is only partly read. */
const isWhole = (b: any): boolean => ![b.state, b.t3?.state, b.chain?.state, b.guard_fp?.state, b.coverage?.t3?.state, b.coverage?.rtk?.state].some((s) => s === "error" || s === "incomplete");
/** A Status that took so long the last time is not even begun before the last known one is out. */
const SLOW_STATUS_MS = 1_000;
const SECRET_NAMES = [...secretsManifest.secrets, ...secretsManifest.stationSecrets].map((s: { name: string }) => s.name);
const PROBE_LINE = "himmel-probe ";
const PROBE_SOURCE = /^[\w ,.:@-]{1,80}$/;
const MAX_STDERR_LINE = 4096;
export const IDLE_TIMEOUT_S = 255;
const IDLE_MARGIN_S = 10;
const PREVIEW_TTL_MS = 5 * 60 * 1000;
const VERIFY_TIMEOUT_MS = 200_000;
const REMOTE_TIMEOUT_MS = 15_000;
export const REPROBE_BUDGET_MS = 60_000;
const MAX_BODY = 16 * 1024;
const AGUI_POLL_MS = 500;
const AGUI_IDLE_MS = 2 * 60 * 1000;
const AGUI_MAX_MS = 4 * 60 * 60 * 1000;
const CHECKOUT = resolve(import.meta.dir, "../..");
const SECURITY_HEADERS: Record<string, string> = { "content-security-policy": "default-src 'self'", "x-frame-options": "DENY" };
const STATIC: Record<string, [string, string]> = {
  "/": ["index.html", "text/html; charset=utf-8"],
  "/app.js": ["app.js", "application/javascript; charset=utf-8"],
  "/render.js": ["render.js", "application/javascript; charset=utf-8"],
  "/health.js": ["health.js", "application/javascript; charset=utf-8"],
  "/tool-health.js": ["tool-health.js", "application/javascript; charset=utf-8"],
  "/agent-setup.js": ["agent-setup.js", "application/javascript; charset=utf-8"],
  "/cost.js": ["cost.js", "application/javascript; charset=utf-8"],
  "/checks.js": ["checks.js", "application/javascript; charset=utf-8"],
  "/judges.js": ["judges.js", "application/javascript; charset=utf-8"],
  "/status.js": ["status.js", "application/javascript; charset=utf-8"],
  "/status-page.js": ["status-page.js", "application/javascript; charset=utf-8"],
  "/status-breakdown.js": ["status-breakdown.js", "application/javascript; charset=utf-8"],
  "/status-ticket.js": ["status-ticket.js", "application/javascript; charset=utf-8"],
  "/status-items.js": ["status-items.js", "application/javascript; charset=utf-8"],
  "/status-now.js": ["status-now.js", "application/javascript; charset=utf-8"],
  "/status-phases.js": ["status-phases.js", "application/javascript; charset=utf-8"],
  "/status-dropped.js": ["status-dropped.js", "application/javascript; charset=utf-8"],
  "/status-alerts.js": ["status-alerts.js", "application/javascript; charset=utf-8"],
  "/status-start.js": ["status-start.js", "application/javascript; charset=utf-8"],
  "/status-notes.js": ["status-notes.js", "application/javascript; charset=utf-8"],
  "/status-machines.js": ["status-machines.js", "application/javascript; charset=utf-8"],
  "/status-desk.js": ["status-desk.js", "application/javascript; charset=utf-8"],
  "/status-live.js": ["status-live.js", "application/javascript; charset=utf-8"],
  "/status-waves.js": ["status-waves.js", "application/javascript; charset=utf-8"],
  "/status-workflow.js": ["status-workflow.js", "application/javascript; charset=utf-8"],
  "/status-chart.js": ["status-chart.js", "application/javascript; charset=utf-8"],
  "/status-follow.js": ["status-follow.js", "application/javascript; charset=utf-8"],
  "/status-gates.js": ["status-gates.js", "application/javascript; charset=utf-8"],
  "/status-flow-list.js": ["status-flow-list.js", "application/javascript; charset=utf-8"],
  "/status.css": ["status.css", "text/css; charset=utf-8"],
  "/status-flow.css": ["status-flow.css", "text/css; charset=utf-8"],
  "/chain-w21.json": ["chain-w21.json", "application/json; charset=utf-8"],
  "/fonts/familjen-normal-400-700.woff2": ["fonts/familjen-normal-400-700.woff2", "font/woff2"],
  "/fonts/plexmono-normal-400.woff2": ["fonts/plexmono-normal-400.woff2", "font/woff2"],
  "/fonts/plexmono-normal-500.woff2": ["fonts/plexmono-normal-500.woff2", "font/woff2"],
  "/fonts/plexmono-normal-600.woff2": ["fonts/plexmono-normal-600.woff2", "font/woff2"],
  "/fonts/OFL-familjen-grotesk.txt": ["fonts/OFL-familjen-grotesk.txt", "text/plain; charset=utf-8"],
  "/fonts/OFL-ibm-plex.txt": ["fonts/OFL-ibm-plex.txt", "text/plain; charset=utf-8"],
  "/setup.js": ["setup.js", "application/javascript; charset=utf-8"],
  "/logos.js": ["logos.js", "application/javascript; charset=utf-8"],
  "/settings.js": ["settings.js", "application/javascript; charset=utf-8"],
  "/settings-page.js": ["settings-page.js", "application/javascript; charset=utf-8"],
  "/luna.js": ["luna.js", "application/javascript; charset=utf-8"],
  "/luna-page.js": ["luna-page.js", "application/javascript; charset=utf-8"],
  "/settings-faces.js": ["settings-faces.js", "application/javascript; charset=utf-8"],
  "/settings-find.js": ["settings-find.js", "application/javascript; charset=utf-8"],
  "/settings-seek.js": ["settings-seek.js", "application/javascript; charset=utf-8"],
  "/basecoat.css": ["basecoat.css", "text/css; charset=utf-8"],
  "/basecoat-core.min.js": ["basecoat-core.min.js", "application/javascript; charset=utf-8"],
  "/basecoat-select.min.js": ["basecoat-select.min.js", "application/javascript; charset=utf-8"],
  "/check.svg": ["check.svg", "image/svg+xml"],
  "/setup.css": ["setup.css", "text/css; charset=utf-8"],
  "/login": ["login.html", "text/html; charset=utf-8"],
  "/login.js": ["login.js", "application/javascript; charset=utf-8"],
  "/app.css": ["app.css", "text/css; charset=utf-8"],
  "/nav.js": ["nav.js", "application/javascript; charset=utf-8"],
  "/theme.css": ["theme.css", "text/css; charset=utf-8"],
  "/tokens.css": ["tokens.css", "text/css; charset=utf-8"],
};
const UI_NAMES_PATH = join(import.meta.dir, "../lib/ui-names.json");
const AGUI_WEB = join(import.meta.dir, "agui-web");
const AGUI_DIST = join(AGUI_WEB, "dist");
const AGUI_TYPES: Record<string, string> = {
  ".html": "text/html; charset=utf-8", ".js": "application/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
  ".map": "application/json", ".svg": "image/svg+xml", ".png": "image/png", ".woff2": "font/woff2",
};
const AGUI_MISSING = `<!doctype html><meta charset="utf-8"><title>AG-UI page not built</title>
<h1>The AG-UI page is not built</h1>
<p>Run <code>himmelctl ui</code> once in your terminal: it builds this page on first use. Then reload this page.</p>
<p>If that build failed, build it by hand from your himmel checkout:</p>
<pre>cd scripts/config-ui/agui-web
bun install
bun run build</pre>
`;
const AGUI_MISSING_READONLY = `<!doctype html><meta charset="utf-8"><title>AG-UI page not built</title>
<h1>The AG-UI page is not built</h1>
<p>This himmel install is in a read-only prefix, so first-use build cannot write the page here.</p>
<p>Install or copy himmel into a writable directory, or ask whoever manages the install prefix to build the AG-UI page once.</p>
`;
const AGUI_LOCK_WAIT_MS = 5 * 60_000;
const AGUI_LOCK_POLL_MS = 50;

function dirReadOnly(dir: string): boolean {
  try {
    accessSync(dir, fsConstants.W_OK);
    return false;
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    return code === "EACCES" || code === "EPERM" || code === "EROFS";
  }
}
function nearestExistingDir(p: string): string | null {
  let cur = resolve(p);
  for (;;) {
    try {
      if (statSync(cur).isDirectory()) return cur;
    } catch (e) {
      const code = (e as NodeJS.ErrnoException).code;
      if (code === "EACCES" || code === "EPERM") return cur;
    }
    const parent = dirname(cur);
    if (parent === cur) return null;
    cur = parent;
  }
}
function isPrefixReadOnly(dist: string, web: string): boolean {
  const dirs = [nearestExistingDir(dist), nearestExistingDir(web)];
  if (existsSync(dist)) dirs.push(nearestExistingDir(dirname(resolve(dist))));
  return dirs.some((d) => d !== null && dirReadOnly(d));
}
function isAguiBuilt(dist: string): boolean {
  return existsSync(join(dist, ".agui-sources")) && existsSync(join(dist, "index.html"));
}
function sleepSync(ms: number): void {
  if (typeof Bun !== "undefined" && typeof Bun.sleepSync === "function") Bun.sleepSync(ms);
  else Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}
function acquireAguiBuildLock(dist: string, waitMs = AGUI_LOCK_WAIT_MS): Lock | { busy: string } {
  const lockPath = join(dirname(resolve(dist)), ".agui-build.lock");
  const deadline = Date.now() + waitMs;
  for (;;) {
    const lock = acquireLock(lockPath);
    if (!("busy" in lock)) return lock;
    if (lock.busy.includes("interrupted") || Date.now() >= deadline) return lock;
    sleepSync(AGUI_LOCK_POLL_MS);
  }
}
function aguiRunError(status: 400 | 404 | 409, census: Fleet["census"] | "failed"): { status: 400 | 404 | 409 | 503; body: string } {
  if (status === 400) return { status, body: "bad run id" };
  if (status === 409) return { status, body: "run id is ambiguous" };
  if (census !== "ok") return { status: 503, body: census === "degraded" ? "fleet census degraded" : "fleet census unavailable" };
  return { status: 404, body: "no such run" };
}

const BUILD_STEP = "cd scripts/config-ui/agui-web && bun run build";
function aguiSourceGone(dist: string, web: string): boolean {
  let listed: unknown;
  try { listed = JSON.parse(readFileSync(join(dist, ".agui-sources"), "utf8")); } catch { return false; }
  return Array.isArray(listed) && listed.some((f) => typeof f === "string" && !existsSync(join(web, "src", f)));
}
function aguiStale(dist: string, web: string): { built: Date; changed: Date } | null {
  let built: Date;
  try { built = statSync(join(dist, "index.html")).mtime; } catch { return null; }
  const gone = aguiSourceGone(dist, web);
  try {
    const src = readdirSync(join(web, "src"), { recursive: true }).map((f) => join(web, "src", String(f)));
    const shared = ["nav.js", "theme.css", "tokens.css", "status-notes.js"].map((f) => join(web, "..", "public", f)).filter((f) => existsSync(f));
    const stats = [join(web, "index.html"), ...src, ...shared].map((f) => statSync(f));
    const newest = (sts: typeof stats) => sts.map((st) => st.mtime).reduce((a, b) => (b > a ? b : a));
    if (gone) return { built, changed: newest(stats) > built ? newest(stats) : new Date() };
    const changed = newest(stats.filter((st) => st.isFile()));
    return changed > built ? { built, changed } : null;
  } catch { return gone ? { built, changed: new Date() } : null; }
}
const stamp = (d: Date) => d.toISOString().replace("T", " ").slice(0, 16) + " UTC";
export function aguiStaleWarning(dist = AGUI_DIST, web = AGUI_WEB): string | null {
  const s = aguiStale(dist, web);
  return s && `himmelctl: ui: the AG-UI page is an old build (dist ${stamp(s.built)}, source changed ${stamp(s.changed)}); rebuild: ${BUILD_STEP}`;
}
function staleBanner(html: string, dist: string, web: string): string {
  const s = aguiStale(dist, web);
  if (!s) return html;
  const banner = `<p id="agui-stale" role="alert">This page is an old build: it was built ${stamp(s.built)}, and its source changed ${stamp(s.changed)}. `
    + `Rebuild it with <code>${BUILD_STEP}</code>, then reload.</p>`;
  if (/<body[^>]*>/i.test(html)) return html.replace(/<body[^>]*>/i, (b) => b + banner);
  return html.replace(/^(\s*<!doctype[^>]*>)?/i, (d) => d + banner);
}

async function aguiFile(dist: string, path: string, web = AGUI_WEB): Promise<Response> {
  let root: string;
  try { root = realpathSync(dist); statSync(join(root, "index.html")); }
  catch {
    let html = AGUI_MISSING;
    if (isPrefixReadOnly(dist, web)) html = AGUI_MISSING_READONLY;
    return new Response(html, { status: 404, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
  }
  let rel: string;
  try { rel = decodeURIComponent(path.slice("/agui/".length)) || "index.html"; } catch { return new Response("not found", { status: 404 }); }
  const real = await fileInside(root, rel.split("/"));
  const type = real && AGUI_TYPES[extname(real)];
  if (!real || !type) return new Response("not found", { status: 404 });
  try {
    const body = real === join(root, "index.html") ? staleBanner(readFileSync(real, "utf8"), root, web) : readFileSync(real);
    return new Response(body, { headers: { "content-type": type, "cache-control": "no-store" } });
  } catch { return new Response("not found", { status: 404 }); }
}

type Env = Record<string, string | undefined>;
export type ServerOpts = {
  port?: number; token?: string; tokenFromFile?: boolean; hostname?: string; env?: Env; onIdle?: () => void;
  root?: string; projectRoot?: string; now?: () => number; actionTimeoutMs?: number; reprobeBudgetMs?: number; feedWaitMs?: number; feedTimeoutMs?: number; verifyTimeoutMs?: number; remoteTimeoutMs?: number; keyFetch?: typeof fetch; keyTool?: string;
  noIdle?: boolean; fleetTtlMs?: number; fleetMaxAgeMs?: number;
  readOnly?: boolean; lookOn?: () => boolean; steps?: Step[];
  fleetScript?: string; aguiPollMs?: number; aguiIdleMs?: number; aguiMaxMs?: number; aguiDist?: string; aguiWeb?: string;
};
type Preview = Resolved & { expires: number };
type Probe = Record<string, { installed: string; health: string }>;

export function newToken(): string {
  return Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("hex");
}

function sameToken(a: string | null, b: string): boolean {
  if (a === null || a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

export const loginPath = (env: Env) => join(env.HOME || homedir(), ".himmel", "state", "ui-login");
export const sessionsPath = (env: Env) => join(env.HOME || homedir(), ".himmel", "state", "ui-sessions");
export const tokenPath = (env: Env) => join(env.HOME || homedir(), ".himmel", "state", "ui-token");

function himmelctlBin(env: Env): string {
  return env.CONFIG_UI_HIMMELCTL ?? resolve(import.meta.dir, "../himmelctl/bin.js");
}

export function stationRoot(checkout: string): string {
  const common = gitCommonDir(checkout);
  return common && basename(common) === ".git" ? dirname(common) : checkout;
}
function askCommonDir(checkout: string, env: Env = withoutGitEnv(process.env)): string {
  try {
    return execFileSync("git", ["-C", checkout, "rev-parse", "--path-format=absolute", "--git-common-dir"], { encoding: "utf8", timeout: 5000, stdio: ["ignore", "pipe", "ignore"], env }).trim();
  } catch { return ""; }
}
const commonDirs = new Map<string, string>();
/** Git is asked once for each checkout: where a checkout belongs does not change while it stands. */
function gitCommonDir(checkout: string): string {
  const known = commonDirs.get(checkout);
  if (known && existsSync(known)) return known;
  const found = askCommonDir(checkout);
  if (found) commonDirs.set(checkout, found);
  return found;
}
function withoutGitEnv<T extends Record<string, string | undefined>>(env: T) {
  const { GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR, ...rest } = env;
  return rest;
}

export type Progress = { i: number; n: number; source: string };
export function parseProbeLine(line: string): Progress | null {
  if (!line.startsWith(PROBE_LINE)) return null;
  let o: unknown;
  try { o = JSON.parse(line.slice(PROBE_LINE.length)); } catch { return null; }
  if (!o || typeof o !== "object") return null;
  const { i, n, source } = o as Record<string, unknown>;
  if (!Number.isInteger(i) || !Number.isInteger(n) || (i as number) < 1 || (i as number) > (n as number) || (n as number) > 64) return null;
  if (typeof source !== "string" || !PROBE_SOURCE.test(source)) return null;
  return { i: i as number, n: n as number, source };
}

function runFeed(env: Env, timeoutMs: number, onProgress: (p: Progress) => void, redact: (v: unknown) => unknown): Promise<string> {
  return new Promise((ok, fail) => {
    const argv = ["--require", join(import.meta.dir, "probe-progress.cjs"), himmelctlBin(env), "report", "--json"];
    const child = execFile("node", argv, { env: env as NodeJS.ProcessEnv, timeout: timeoutMs, maxBuffer: 64 * 1024 * 1024 }, (err, stdout) => {
      if (err) return fail(err);
      try { ok(JSON.stringify(redact(JSON.parse(stdout)))); } catch (e) { fail(e); }
    });
    let buf = "";
    child.stderr?.on("data", (d: Buffer | string) => {
      buf += String(d);
      const lines = buf.split("\n");
      buf = lines.pop()!.slice(-MAX_STDERR_LINE);
      for (const l of lines) { const p = parseProbeLine(l.replace(/\r$/, "")); if (p) onProgress(p); }
    });
  });
}

const gzipBody = promisify(gzip) as (b: ArrayBuffer) => Promise<Buffer>;
/** The Status answers are the only large ones. This runs after the second mask, which reads the body as text. */
async function zipped(req: Request, res: Response): Promise<Response> {
  if (res.status !== 200 || new URL(req.url).pathname !== "/api/status" || !/\bgzip\b/.test(req.headers.get("accept-encoding") ?? "")) return res;
  const headers = new Headers(res.headers);
  headers.set("content-encoding", "gzip");
  headers.set("vary", "accept-encoding");
  return new Response(await gzipBody(await res.arrayBuffer()), { status: 200, headers });
}
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

export function startServer(opts: ServerOpts = {}): { server: import("bun").Server; port: number; token: string; stop: () => void } {
  if (opts.hostname !== undefined && opts.hostname !== LOOPBACK) throw new Error(`config-ui binds ${LOOPBACK} only (got ${opts.hostname})`);
  const env = opts.env ?? process.env;
  const readOnly = !!opts.readOnly;
  scrubProviderKeys(env);
  const token = opts.token ?? newToken();
  const idleMs = Number(env.CONFIG_UI_IDLE_MS) > 0 ? Number(env.CONFIG_UI_IDLE_MS) : DEFAULT_IDLE_MS;
  const now = opts.now ?? Date.now;
  const root = opts.root ?? CHECKOUT;
  const projectRoot = opts.projectRoot ?? process.cwd();
  const trackerRoot = opts.projectRoot ?? opts.root ?? process.cwd();
  const senv = () => settingsEnv(stationRoot(trackerRoot), env);
  const FLEET_HEALTH: Record<string, () => unknown> = { "/api/machines": machinesReader(env, root, now), "/api/desk": () => ({ ...readDesk(env, now()), causes: readStartCauses(env, now()) }) };
  const setupOpts = { env, home: env.HOME || homedir(), himmelRoot: root, projectRoot };
  const himmelctl = himmelctlBin(env);
  const stateDir = join(env.HOME || homedir(), ".himmel", "state", "config-ui");
  const lockPath = join(stateDir, "write.lock");
  const auditPath = join(stateDir, "actions.jsonl");
  const rebuildLockPath = join(stateDir, "rebuild.lock");
  const keyOpts = { ...setupOpts, results: join(stateDir, "key-tests.json"), fetch: opts.keyFetch ?? fetch, now, keyTool: opts.keyTool ?? join(import.meta.dir, "../lib/himmel-secrets") };
  const locked = async (write: () => Response | Promise<Response>): Promise<Response> => {
    const lock = writeLock();
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    try { return await write(); } finally { lock.release(); }
  };
  const configRows = async () => {
    const r = await runChild(["node", himmelctl, "config", "list", "--json"], { cwd: root, env, timeoutMs: 30_000 });
    if (r.rc !== 0) throw new Error(`the settings could not be listed: ${r.stderr.trim()}`);
    return JSON.parse(r.stdout).rows;
  };
  const writeLock = (): Lock | Busy => {
    const lock = acquireLock(lockPath);
    if ("busy" in lock || !lockLive(rebuildLockPath)) return lock;
    lock.release();
    return { busy: "a rebuild is running" };
  };
  const auth = createAuth(loginPath(env), now, env, opts.noIdle && !opts.readOnly ? sessionsPath(env) : null);
  const onFile = (p: string): string | null => {
    try {
      const v = readPrivateFile(p, "token file", "delete it")?.trim();
      return v && /^[0-9a-f]{64}$/.test(v) ? v : null;
    } catch { return null; }
  };
  const loginStamp = (): string | null => {
    try { return readPrivateFile(join(dirname(loginPath(env)), "ui-login-changed"), "stamp file", "delete it") ?? ""; } catch { return null; }
  };
  const atStart = loginStamp();
  const holds = (got: string | null) => {
    const now = loginStamp();
    const want = opts.tokenFromFile ? onFile(tokenPath(env)) : now !== null && now === atStart ? token : null;
    return want !== null && sameToken(got, want);
  };
  const accountOpts = { loginPath: loginPath(env), serviceMode: !!opts.noIdle, env };
  const reprobeMs = opts.reprobeBudgetMs ?? REPROBE_BUDGET_MS;
  const table = buildTable({ root, cadenceRoot: env.HIMMEL_REPORT_CADENCE_ROOT ?? root, himmelctl, ...loadRegistries(root) });
  const previews = new Map<string, Preview>();
  const publicRoot = join(import.meta.dir, "public");
  let actionWorst = 0;
  for (const [, spec] of table) actionWorst = Math.max(actionWorst, opts.actionTimeoutMs ?? spec.timeoutMs);
  const worstRouteMs = 2 * reprobeMs + actionWorst;
  if (IDLE_TIMEOUT_S * 1000 < worstRouteMs + IDLE_MARGIN_S * 1000) {
    throw new Error(`config-ui: idleTimeout ${IDLE_TIMEOUT_S}s does not cover the worst route budget ${worstRouteMs}ms plus ${IDLE_MARGIN_S}s`);
  }

  const seen = new Set<string>();
  let literalsAt = -Infinity, literalsMemo: string[] = [], literalsEpoch = 0, literalsDirty = false;
  let storing = 0;
  let literalsKnown = false, literalsFailed = false, keyStoreUnread = false;
  let readsStarted = 0, readsApplied = 0, storeLocks = 0;
  const signedIn = new WeakMap<Request, boolean>();
  const storeUnread = () => keyStoreUnread || literalsFailed;
  let literalsRun: { done: Promise<void>; slow: boolean; epoch: number } | null = null;
  const NOT_SECRET_ENV = new Set(["HIMMEL_SECRETS_KEYRING", "HIMMEL_SECRETS_RUNTIME_DIR"]);
  const envForLiterals = () => Object.fromEntries(Object.entries(env).filter(([k]) => !NOT_SECRET_ENV.has(k)));
  const absorb = (values: string[]): void => {
    for (const v of values.flatMap((x) => [x, ...x.split(/\r?\n/).map((line) => line.trim())])) {
      seen.add(v);
      seen.add(JSON.stringify(v).slice(1, -1));
    }
    literalsMemo = [...seen];
  };
  const keychainText = (v: string): string => {
    if (!/^(?:[0-9a-f]{2})+$/i.test(v)) return "";
    try {
      const plain = new TextDecoder("utf-8", { fatal: true }).decode(Buffer.from(v, "hex"));
      return /[^\x20-\x7e]/.test(plain) ? plain : "";
    } catch { return ""; }
  };
  const LISTED = new Set(SECRET_NAMES);
  const linkBase = (name: string, v: string): boolean => name === "JIRA_BASE_URL" && !v.includes("@");
  const listed = (values: Record<string, string>): string[] => Object.entries(values).flatMap(([k, v]) => { const name = k.replace(/^export\s+/, ""); return v && LISTED.has(name) && !linkBase(name, v) ? [v] : []; });
  const readLiterals = async (): Promise<void> => {
    const epoch = literalsEpoch, turn = ++readsStarted;
    let failed = false, unread = false;
    const held = <T>(read: () => T, none: T): T => {
      try { return read(); } catch (e) { failed ||= !["ENOENT", "EISDIR", "ENOTDIR"].includes((e as NodeJS.ErrnoException).code ?? ""); return none; }
    };
    const text = (file: string): string => held(() => readFileSync(file, "utf8"), "");
    const entries = (folder: string): string[] => held(() => readdirSync(folder), []);
    for (const file of new Set([join(root, ".env"), ...secretStore.storePaths({ ...setupOpts, projectRoot: root })])) {
      const raw = text(file);
      absorb(envValues(raw, parseDotEnv, {}));
      absorb(listed(parseDotEnv(raw)));
    }
    absorb(envValues("", parseDotEnv, envForLiterals()));
    const mcp = secretStore.mcpDir(setupOpts);
    for (const server of entries(mcp)) for (const key of entries(join(mcp, server))) {
      const value = text(join(mcp, server, key)).trim();
      if (!linkBase(key, value)) absorb([value]);
    }
    for (const file of held(() => behaviourConfig.configFiles(setupOpts, "JIRA_BASE_URL"), [])) text(file);
    absorb(listed(readConfLayers(env)));
    const notRead = (status: number): void => { if (status === 4) unread = true; else failed = true; };
    const stored = (names: string[], at = "/", flags: string[] = []) => resolveSecretsAsync(at, names.filter(projectKeyName), { ...env, CREDENTIALS_DIRECTORY: "", ...Object.fromEntries(names.filter(projectKeyName).map((n) => [n, ""])) }, notRead, flags);
    const [served, own, projects] = await Promise.all([resolveSecretsAsync(root, SECRET_NAMES, env, notRead), keyringNames(root, env, notRead).then((names) => stored(names)), keyringProjects(env, notRead)]);
    const ofProjects = await Promise.all(projects.map(async (path) => stored(await keyringNames("/", env, notRead, ["--kept-for", path]), "/", ["--kept-for", path])));
    absorb([own, ...ofProjects].flatMap((m) => Object.values(m)).flatMap((v) => [v, keptKey(v).key, keychainText(v)]).filter(Boolean));
    const decoded = Object.fromEntries(Object.entries(served).map(([k, v]) => [k, keychainText(v)]));
    for (const values of [served, decoded]) {
      absorb(envValues("", parseDotEnv, values));
      absorb(listed(values));
    }
    if (turn > readsApplied) {
      readsApplied = turn;
      literalsFailed = failed;
      if (!failed) {
        if (unread && !keyStoreUnread) storeLocks++;
        keyStoreUnread = unread;
      }
    }
    literalsKnown ||= !failed;
    if (epoch === literalsEpoch) { literalsAt = now(); literalsDirty = false; }
  };
  const startLiteralsRead = (): { done: Promise<void>; slow: boolean; epoch: number } => {
    if (literalsRun && literalsRun.epoch === literalsEpoch) return literalsRun;
    const run = { slow: false, epoch: literalsEpoch, done: readLiterals().catch(() => { literalsFailed = true; }).finally(() => { if (literalsRun === run) literalsRun = null; }) };
    return literalsRun = run;
  };
  const invalidateLiterals = (): void => { literalsEpoch++; literalsAt = -Infinity; literalsDirty = true; };
  const freshLiterals = async (): Promise<void> => {
    for (let round = 0; round < 2 && now() - literalsAt >= LITERALS_TTL_MS; round++) {
      const run = startLiteralsRead();
      if (literalsDirty) { await run.done; continue; }
      if (run.slow) return;
      let timer: ReturnType<typeof setTimeout> | undefined;
      const late = await Promise.race([run.done.then(() => false), new Promise<boolean>((r) => { timer = setTimeout(() => r(true), LITERALS_WAIT_MS); })]);
      clearTimeout(timer);
      if (late) { run.slow = true; return; }
    }
  };
  const listCurrent = () => readsApplied === readsStarted && !literalsFailed && !literalsDirty && now() - literalsAt < LITERALS_TTL_MS;
  const awaitList = async (again = false): Promise<boolean> => {
    if (again) literalsRun = null;
    if (again || !listCurrent()) await startLiteralsRead().done;
    while (!literalsFailed && readsApplied < readsStarted && literalsRun) await literalsRun.done;
    return listCurrent();
  };
  const NOT_CURRENT = "the key list could not be read again; nothing is sent";
  const NOT_SHOWN = "the request may have gone through, but its result is not shown: the key list could not be read again. Check the current state before you repeat it";
  const secretLiterals = (): string[] => {
    if (now() - literalsAt >= LITERALS_TTL_MS) void startLiteralsRead();
    return literalsMemo;
  };
  const redactOut = <T>(v: T): T => redactDeep(v, { literals: secretLiterals() });
  process.env.HIMMEL_SETTINGS_SOURCE = "page";
  const stationEnv: Env = { ...env, HIMMELCTL_REPO_ROOT: env.HIMMELCTL_REPO_ROOT || stationRoot(root), HIMMEL_SETTINGS_SOURCE: "page" };
  const capEnvFile = () => envFileOf(env.HIMMELCTL_REPO_ROOT || stationRoot(root));
  const childOpts = (p: Resolved, lock: Lock) => ({ cwd: p.cwd, env: p.action.startsWith("config.") ? stationEnv : env, timeoutMs: opts.actionTimeoutMs ?? p.timeoutMs, onSpawn: lock.setGroup });

  async function reprobe(rowIds: string[]): Promise<{ probe: Probe | null; state: string }> {
    if (rowIds.length === 0) return { probe: {}, state: "ok" };
    const r = await runChild(["node", himmelctl, "report", "--json", "--items", rowIds.join(",")], { cwd: root, env, timeoutMs: reprobeMs });
    if (r.timedOut) return { probe: null, state: "re-probe timed out" };
    if (r.rc !== 0) return { probe: null, state: "re-probe failed" };
    try {
      const probe: Probe = {};
      for (const row of JSON.parse(r.stdout).rows || []) if (rowIds.includes(row.id)) probe[row.id] = { installed: String(row.installed?.state ?? ""), health: String(row.health ?? "") };
      return { probe, state: rowIds.every((id) => id in probe) ? "ok" : "re-probe incomplete" };
    } catch { return { probe: null, state: "re-probe failed" }; }
  }
  const healthOf = (p: Probe | null) => p && Object.fromEntries(Object.entries(p).map(([k, v]) => [k, v.health]));

  async function previewRoute(b: Record<string, unknown>): Promise<Response> {
    let p: Resolved;
    try { p = resolveAction(table, b.action, b.target, b.value); }
    catch (e) { if (e instanceof ActionError) return json({ error: e.message }, 400); throw e; }
    const lock = writeLock();
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    let r;
    try { r = await runChild(p.dryArgv, childOpts(p, lock)); } finally { lock.release(); }
    const output = r.stdout + r.stderr;
    if (r.rc !== 0) return json(redactOut({ error: r.timedOut ? "dry-run timed out" : "dry-run failed", rc: r.rc, output }), 422);
    for (const [k, v] of previews) if (v.expires <= now()) previews.delete(k);
    const previewId = Buffer.from(crypto.getRandomValues(new Uint8Array(16))).toString("hex");
    previews.set(previewId, { ...p, expires: now() + PREVIEW_TTL_MS });
    return json({ previewId, ...redactOut({ command: shellLine(p.dryArgv), output, consent: p.consent, effect: p.effect, bank: p.bank }), expiresInMs: PREVIEW_TTL_MS });
  }

  async function runRoute(b: Record<string, unknown>, onStart: () => void): Promise<Response> {
    const id = typeof b.previewId === "string" ? b.previewId : "";
    const p = previews.get(id);
    if (!p || p.expires <= now()) { previews.delete(id); return json({ error: "preview id missing, expired or used" }, 409); }
    if (b.action !== p.action || b.target !== p.target || (b.value ?? null) !== p.value) return json({ error: "preview id is bound to a different action" }, 409);
    if (p.consent.kind === "typed" && b.consent !== p.consent.expect) return json({ error: "typed consent does not match" }, 403);
    const lock = writeLock();
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    previews.delete(id);
    let before, r, after, failed = false, counted = false;
    try {
      before = await reprobe(p.rowIds);
      onStart();
      storing++; counted = true;
      r = await runChild(p.argv, childOpts(p, lock));
      after = await reprobe(p.rowIds);
    } catch { failed = true; } finally { if (counted) storing--; lock.release(); }
    let audit = "ok";
    try { appendAudit(auditPath, { time: new Date(now()).toISOString(), action: p.action, target: p.target, value: p.value, argv: p.argv, rc: r?.rc ?? null, before: healthOf(before?.probe ?? null), after: healthOf(after?.probe ?? null), ...(failed ? { outcome: "error" as const } : {}) }); }
    catch { audit = "failed"; }
    if (failed || !r || !before || !after) { invalidateLiterals(); return json({ error: "internal error", audit }, 500); }
    const reprobeState = before.state !== "ok" ? before.state : after.state;
    invalidateLiterals();
    await freshLiterals();
    return json(redactOut({ rc: r.rc, timedOut: r.timedOut, command: shellLine(p.argv), output: r.stdout + r.stderr, before: before.probe, after: after.probe, reprobe: reprobeState, audit }));
  }

  const settingsChild = (argv: string[], cwd: string, lock?: Lock) => runChild(argv, { cwd, env: stationEnv, timeoutMs: opts.actionTimeoutMs ?? SETTINGS_TIMEOUT_MS, onSpawn: lock?.setGroup });
  const settingsRows = async (cwd: string) => rowsOf(await settingsChild(["node", himmelctl, "config", "list", "--json"], cwd));
  async function settingsHistory(): Promise<Response> {
    try {
      const { list } = projectsNow(), real = (p: string) => { try { return realpathSync(p); } catch { return p; } };
      const nameOf = (folder?: string) => folder && (list.find((p) => p.path === folder || real(p.path) === folder)?.name ?? basename(folder));
      const rows = historyOf(await settingsChild(["node", himmelctl, "config", "history", "--json"], projectRoot));
      return json(redactOut({ rows: rows.map((r) => ({ ...r, projectName: nameOf(r.project) })) }));
    }
    catch (e) { if (e instanceof SettingsError) return json(redactOut({ error: e.message }), 400); throw e; }
  }
  const settingsGet = (path: string, ask: URLSearchParams, session: boolean) => {
    if (path === "/api/vault" || path === "/api/folders") return vaultRoute(ask, path);
    return path === "/api/settings/history" ? settingsHistory() : settingsRoute(ask.get("project"), null, session);
  };
  async function settingsRoute(name: unknown, b: Record<string, unknown> | null, session: boolean): Promise<Response> {
    const { current, list } = projectsNow();
    const folderOf = (project: string | null) => (project === null ? "/" : list.find((p) => p.name === project)?.path);
    const view = name === "*" ? null : (name as string | undefined) ?? current;
    const folder = folderOf(view);
    if (!folder) return json({ error: "no such project" }, 404);
    const canOwn = (project: string) => { const at = folderOf(project); return !at || ownFile(at, env.HIMMELCTL_REPO_ROOT || stationRoot(root)); };
    const shownNow = async () => ({ project: view, current, projects: list.map((p) => p.name), own: Object.fromEntries(list.map((p) => [p.name, ownOf(p.path)])), rows: (await settingsRows(folder)).map((r) => ({ ...r, perProject: !!r.perProject && (view === null || canOwn(view)) })) });
    try {
      if (!b) return json(redactOut(await shownNow()));
      if (opts.noIdle && !session) return json({ error: "log in first, then save again" }, 403);
      const places = readPlaces(b, himmelctl, current, canOwn);
      if (places.some((p) => !folderOf(p.project))) return json({ error: "no such project" }, 404);
      const lock = writeLock();
      if ("busy" in lock) return json({ error: lock.busy }, 409);
      const results: Saved[] = [];
      try {
        for (const { project, changes, inView } of places) for (const c of changes) {
          const r = await settingsChild(c.argv, inView ? folder : folderOf(project)!, lock);
          results.push({ project, path: c.path, ...(r.rc === 0 ? { ok: true } : { ok: false, error: reasonOf(r) }) });
          appendAudit(auditPath, redactOut({ time: new Date(now()).toISOString(), action: "settings.save", target: c.path, value: c.value, argv: c.argv, rc: r.rc, before: null, after: null }));
        }
      } finally { lock.release(); invalidateLiterals(); dropFeed(); }
      return json(redactOut({ results, ...(await shownNow()) }));
    } catch (e) { if (e instanceof SettingsError) return json(redactOut({ error: e.message }), 400); throw e; }
  }

  const steps = createSteps({ steps: opts.steps ?? STEPS, himmelctl, env: stationEnv, now, onEnd: (argv, rc) => {
    active--; if (deferred && active === 0) { deferred = false; bump(); }
    invalidateLiterals(); dropFeed();
    appendAudit(auditPath, { time: new Date(now()).toISOString(), action: "step.run", target: argv.slice(0, 2).join(" "), value: null, argv: ["himmelctl", ...argv], rc, before: null, after: null });
  } });
  async function stepRoute(path: string, b: Record<string, unknown>, session: boolean): Promise<Response> {
    if (opts.noIdle && !session) return json({ error: "log in first, then try again" }, 403);
    const { current, list } = projectsNow();
    const project = list.find((p) => p.name === (b.project ?? current));
    if (!project) return json({ error: "no such project" }, 404);
    const r = path === "/api/step/preview" ? await steps.preview(b, project.path) : steps.run(b.previewId);
    if (r.status === 202) active++;
    return json(redactOut(r.body), r.status);
  }

  let remoting: Promise<Record<string, unknown>> | null = null;
  let verifying: Promise<Record<string, unknown>> | null = null;
  function verifyRoute(): Promise<Response> {
    verifying ??= verifyDoctor({ env, doctor: env.HIMMEL_REPORT_DOCTOR || join(stationRoot(root), "scripts", "himmel-doctor.sh"), cwd: root, timeoutMs: opts.verifyTimeoutMs ?? VERIFY_TIMEOUT_MS, redact: redactOut })
      .finally(() => { verifying = null; });
    return verifying.then((body) => json(body), () => json({ state: "error", error: "internal error" }, 500));
  }

  function setupWriteRoute(write: () => SecretResult): Response {
    const lock = writeLock();
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    let r;
    try { r = write(); } finally { lock.release(); }
    let auditFailed = false;
    if (r.audit) {
      try {
        appendAudit(auditPath, { time: new Date(now()).toISOString(), action: r.audit.action, target: r.audit.target, value: null, argv: [], rc: r.audit.ok ? 0 : 1,
          before: null, after: null, ...(r.audit.ok ? {} : { outcome: "error" as const }) });
      } catch { auditFailed = true; }
    }
    if (r.status === 200) { dropFeed(); invalidateLiterals(); }
    return json(auditFailed ? { ...r.body, audit: "failed" } : r.body, r.status);
  }

  async function loginRoute(req: Request, path: string, origin: string): Promise<Response> {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (req.headers.get("origin") !== origin) return new Response("bad origin", { status: 403 });
    if ((req.headers.get("content-type") || "").split(";")[0].trim().toLowerCase() !== "application/json") return new Response("json only", { status: 415 });
    if (path === "/api/logout") {
      const ended = auth.logout(req.headers.get("cookie"));
      const r = ended ? json({ ok: true }) : json({ error: "you are logged out here, but a restart may accept the old session: ~/.himmel/state/ui-sessions can be neither written nor removed" }, 500);
      r.headers.set("set-cookie", clearedCookie());
      return r;
    }
    let b: Record<string, unknown>;
    try { b = JSON.parse(await req.text()); } catch { return json({ error: "bad json" }, 400); }
    if (!b || typeof b !== "object") return json({ error: "bad json" }, 400);
    const l = auth.login(b.user, b.password);
    if (l.status !== 200) {
      const r = json({ error: l.error }, l.status);
      if (l.status === 429) r.headers.set("retry-after", String(l.retryAfterS));
      return r;
    }
    const r = json({ ok: true });
    r.headers.set("set-cookie", sessionCookie(l.session));
    return r;
  }

  let idle: ReturnType<typeof setTimeout> | undefined;
  let active = 0, deferred = false;
  const bump = () => {
    if (opts.noIdle) return;
    clearTimeout(idle);
    idle = setTimeout(() => {
      if (active > 0) { deferred = true; return; }
      (opts.onIdle ?? (() => process.exit(0)))();
    }, idleMs);
  };

  const here = stationRoot(projectRoot);
  const projectsNow = () => readProjects(env, here);
  /** The key tool keeps a project's keys under the checkout that git names, so that has to be this folder. */
  const isItself = (path: string): boolean => {
    try { return realpathSync(path) === path && realpathSync(dirname(askCommonDir(path, setupOpts.env))) === path; } catch { return false; }
  };
  /** Only a certain answer counts: a folder that cannot be read, or a git that fails, makes no key a lost one. */
  const isGone = (path: string): boolean => {
    try { if (realpathSync(path) !== path) return true; lstatSync(join(path, ".git")); }
    catch (e) { return ["ENOENT", "ENOTDIR"].includes((e as NodeJS.ErrnoException).code ?? ""); }
    const common = askCommonDir(path, setupOpts.env);
    try { return common !== "" && realpathSync(dirname(common)) !== path; } catch { return false; }
  };
  type FeedRun = {
    startedAt: number; done: boolean; body?: string; error?: string; at: number; promise: Promise<void>;
    epoch: number; progress: Progress | null; waiters: (() => void)[];
  };
  let feedRun: FeedRun | null = null;
  let feedLast: { body: string; at: number } | null = null;
  let feedEpoch = 0;
  const dropFeed = (): void => { if (readOnly) return; feedRun = null; feedLast = null; feedEpoch++; ownReportOnly = true; };
  const saved = (r: { status: number; body: unknown }): Response => { if (r.status === 200) dropFeed(); return json(redactOut(r.body), r.status); };
  function afterPassword(password: unknown, write: () => Response | Promise<Response>): Response | Promise<Response> {
    const no = auth.confirm(password);
    if (!no) return write();
    const r = json({ error: no.error }, no.status === 404 ? 412 : no.status);
    if (no.status === 429) r.headers.set("retry-after", String(no.retryAfterS));
    return r;
  }
  function testForgotten(r: SecretResult): SecretResult {
    if (r.status === 200) forgetTest(keyOpts, String(r.body.name));
    return r;
  }
  const PROJECT_GONE = "the folder of this project is gone, has no Git or leads to another place; set the project up again";
  async function keysGet(asked: string | null): Promise<Response> {
    const project = projectsNow().list.find((p) => p.name === asked);
    if (asked !== null && !project) return json({ error: "unknown project" }, 400);
    if (project && !isItself(project.path)) return json({ error: PROJECT_GONE }, 409);
    const [list, lost] = await Promise.all([keyList(keyOpts, project), lostKeys(setupOpts.env, isGone)]);
    return json(redactOut({ ...list, lost }));
  }
  async function keyRoute(b: Record<string, unknown>): Promise<Response> {
    const { project: asked, folder, name, value } = b, project = projectsNow().list.find((p) => p.name === asked);
    if (folder !== undefined) {
      const lost = value === null && asked == null && (await lostKeys(setupOpts.env, isGone)).find((k) => k.name === name && k.folder === folder);
      if (!lost) return json({ error: "no key of this name is kept for a folder that is gone" }, 400);
      return setupWriteRoute(() => keyWrite({ name, value }, setupOpts, [], { name: basename(lost.folder), path: lost.folder, gone: true }));
    }
    if (asked != null && !project) return json({ error: "unknown project" }, 400);
    if (project && !isItself(project.path)) return json({ error: PROJECT_GONE }, 409);
    const held = project ? await keyringNames(project.path, setupOpts.env, undefined, ["--project"]) : await keyringNames(setupOpts.himmelRoot, setupOpts.env);
    return setupWriteRoute(() => {
      const r = keyWrite(b, setupOpts, held, project && { ...project, site: siteOf(projectJira(project.path)?.url ?? "") });
      return project ? r : testForgotten(r);
    });
  }
  const settingReads: Record<string, () => { status: number; body: unknown } | Promise<{ status: number; body: unknown }>> = {
    "/api/vm": () => readVm(),
    "/api/review-gate": () => readGate(env),
    "/api/fleet-cap": () => readCap(capEnvFile(), env),
    "/api/api-roles": () => readRoles(env),
  };
  const settingWrites: Record<string, (b: Record<string, unknown>, session: boolean) => Response | Promise<Response>> = {
    "/api/review-gate": (b) => locked(() => saved(writeGate(env, b))),
    "/api/api-roles": (b) => locked(async () => saved(await saveRoles(b, env))),
    "/api/fleet-cap": (b) => locked(() => saved(writeCap(capEnvFile(), env, b))),
    "/api/vm": (b, session) => locked(() => saved(writeVm(b, { session }))),
    "/api/config/protected": (b) => afterPassword(b.password, () => locked(async () => saved(await writeProtected(b, configRows)))),
    "/api/config/key": (b) => afterPassword(b.password, () => keyRoute(b)),
    "/api/keys/connect": (b) => afterPassword(b.password, () => locked(async () => saved(await vaultConnect(b, keyOpts)))),
    "/api/keys/test": async (b) => { const r = await keyTest(b, keyOpts); return json(redactOut(r.body), r.status); },
  };
  const wake = (run: FeedRun) => { for (const w of run.waiters.splice(0)) w(); };
  /** After a change here only a run that began later counts, so a saved report of another server does not. */
  let ownReportOnly = false;
  const sharedReport = (): { body: string; at: number } | null => {
    const { current, list } = projectsNow(), got = ownReportOnly ? null : loadFeed(env, list, current);
    return got && { body: wholeFeed(got.body), at: Date.parse(got.at) };
  };
  const recent = (at: number): boolean => now() - at < FEED_CACHE_MS && at - now() < FEED_CACHE_MS;
  /** Where the lock cannot be written, the run goes on without one: a page that shows no report helps nobody. */
  const doctorTurn = (): Pick<Lock, "release"> | Busy => {
    try { return acquireLock(join(stateDir, "doctor.lock")); } catch { return { release: () => {} }; }
  };
  /** One doctor run per computer at a time: who finds another one running waits and takes its report. */
  async function doctorReport(run: FeedRun, onProgress: (p: Progress) => void): Promise<string> {
    const limit = opts.feedTimeoutMs ?? FEED_TIMEOUT_MS;
    for (const end = Date.now() + limit; ;) {
      const lock = doctorTurn();
      try {
        const shared = sharedReport();
        if (shared && recent(shared.at)) return shared.body;
        if (!("busy" in lock)) {
          const body = await runFeed(env, limit, onProgress, redactOut), { current, list } = projectsNow();
          if (run.epoch === feedEpoch) {
            saveFeed(env, current, body, list.find((p) => p.name === current)?.path);
            ownReportOnly = false;
          }
          return body;
        }
      } finally { if (!("busy" in lock)) lock.release(); }
      if (Date.now() >= end) throw new Error("another doctor run does not end");
      await Bun.sleep(FEED_TURN_MS);
    }
  }
  function feedStart(): FeedRun | null {
    if (feedRun && !feedRun.done) return feedRun;
    if (feedRun?.error && feedRun.epoch === feedEpoch && now() - feedRun.at < FEED_RETRY_MS) return feedRun;
    if (feedLast && now() - feedLast.at < FEED_CACHE_MS) return null;
    const shared = sharedReport();
    if (shared && (!feedLast || readOnly || recent(shared.at))) feedLast = shared;
    if (readOnly || (shared && recent(shared.at))) return null;
    const run: FeedRun = { startedAt: now(), done: false, at: 0, promise: Promise.resolve(), epoch: feedEpoch, progress: null, waiters: [] };
    active++;
    const onProgress = (p: Progress) => { if (!run.progress || p.i > run.progress.i) { run.progress = p; wake(run); } };
    run.promise = doctorReport(run, onProgress)
      .then((b) => { run.body = b; if (run.epoch === feedEpoch) feedLast = { body: b, at: now() }; }, () => { run.error = "himmelctl report --json failed or timed out"; })
      .finally(() => { run.done = true; run.at = now(); wake(run); active--; if (deferred && active === 0) { deferred = false; bump(); } });
    return feedRun = run;
  }
  const maskFeed = (body: string): string => {
    const literals = secretLiterals();
    try { return JSON.stringify(redactDeep(JSON.parse(body), { literals })); } catch { return String(redactDeep(body, { literals })); }
  };
  const feedBody = (body: string) => new Response(maskFeed(body), { headers: { "content-type": "application/json", "cache-control": "no-store" } });
  const maskedText = createMask(() => seen.size, (v) => redact(v, { literals: secretLiterals(), idKey: true }) as string);
  const maskLiterals = (body: string, stream = false): string => {
    const o = { literals: secretLiterals(), idKey: true }, text = stream ? (v: string) => redact(v, o) as string : maskedText;
    const deep = (v: unknown): unknown => typeof v === "string" ? text(v) : Array.isArray(v) ? v.map(deep) : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, deep(x)])) : v;
    const one = (s: string): string => { try { return JSON.stringify(deep(JSON.parse(s))); } catch { return redact(s, o); } };
    return stream && /^(data: |: )/.test(body) ? body.split("\n").map((l) => l.startsWith("data: ") ? `data: ${one(l.slice(6))}` : l).join("\n") : one(body);
  };
  const maskAgain = async (res: Response, epoch: number, seenThen: number, wrote: boolean): Promise<Response> => {
    if ((epoch === literalsEpoch && storing === 0 && listCurrent() && seen.size === seenThen) || res.body === null || !/^(application\/json|text\/plain)/.test(res.headers.get("content-type") ?? "")) return res;
    let text = await res.text();
    for (let round = 0; round < 3 && (round === 0 || epoch !== literalsEpoch); round++) {
      epoch = literalsEpoch;
      if (!(await awaitList(storing > 0))) return json({ error: wrote ? NOT_SHOWN : NOT_CURRENT }, 503);
      text = maskLiterals(text);
    }
    if (epoch !== literalsEpoch) return json({ error: "internal error" }, 500);
    const headers = new Headers(res.headers);
    headers.delete("content-length");
    return new Response(text, { status: res.status, statusText: res.statusText, headers });
  };
  const guardStream = (inner: ReadableStream<Uint8Array>, signedAt: string | null): ReadableStream<Uint8Array> => {
    const openedAt = literalsDirty ? -1 : literalsEpoch;
    const openedSeen = seen.size, openedLocks = storeLocks;
    const reader = inner.getReader();
    const dec = new TextDecoder(), enc = new TextEncoder();
    return new ReadableStream<Uint8Array>({
      async pull(c) {
        const next = await reader.read();
        if (next.done) return c.close();
        let chunk = next.value;
        if (openedAt !== literalsEpoch || storing > 0 || seen.size !== openedSeen || !listCurrent() || storeLocks !== openedLocks) {
          if (!(await awaitList(storing > 0)) || storeLocks !== openedLocks) {
            c.enqueue(enc.encode(`data: ${JSON.stringify({ type: "RUN_ERROR", message: NOT_CURRENT })}\n\n`));
            c.close();
            return reader.cancel();
          }
          chunk = enc.encode(maskLiterals(dec.decode(chunk), true));
        }
        if (signedAt === null || loginStamp() !== signedAt) { c.close(); return reader.cancel(); }
        c.enqueue(chunk);
      },
      cancel: (why) => reader.cancel(why),
    });
  };
  /** looking: whoever may only look gets the last report and starts no check. */
  async function feedRoute(req: Request, looking: boolean): Promise<Response> {
    if (!looking && new URL(req.url).searchParams.get("refresh") === "1") dropFeed();
    const run = looking ? null : feedStart();
    const last = feedLast;
    if (last) return feedBody(last.body);
    if (!run) return json({ state: "read-only", reason: looking ? "there is no report yet, and this sign-in may only look" : "there is no report yet, and a read-only page starts no check; open the page without --read-only once" }, 502);
    let t: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([run.promise, new Promise<void>((r) => { run.waiters.push(r); }), new Promise((r) => { t = setTimeout(r, opts.feedWaitMs ?? FEED_WAIT_MS); })]);
    clearTimeout(t);
    if (!run.done) return json({ state: "running", startedAt: run.startedAt, elapsedMs: now() - run.startedAt, progress: run.progress }, 202);
    if (run.body !== undefined) return feedBody(run.body);
    return json({ state: "error", reason: run.error }, 502);
  }
  const fleetScript = opts.fleetScript ?? join(CHECKOUT, "scripts/config-ui/fleet.sh");
  let fleetRun: ReturnType<typeof readFleet> | null = null;
  const warmSecretLiterals = (): void => { void freshLiterals(); };
  function fleetOnce(): ReturnType<typeof readFleet> {
    if (fleetRun) return fleetRun;
    fleetRun = readFleet({
      script: fleetScript, env, home: env.HOME || homedir(), now: now(),
      redact: (v) => String(redactOut(v)),
    }).finally(() => { fleetRun = null; });
    warmSecretLiterals();
    return fleetRun;
  }
  async function resolveAguiRun(run: string): Promise<{ path: string } | { status: 400 | 404 | 409 | 503; body: string }> {
    const home = env.HOME || homedir();
    const discover = (): Promise<Fleet["census"] | "failed"> => fleetOnce().then((f) => f.census, () => "failed" as const);
    let found = await resolveJournal(home, run);
    let census: Fleet["census"] | "failed" = "ok";
    if ("status" in found && found.status === 404) {
      const joined = fleetRun !== null;
      census = await discover();
      found = await resolveJournal(home, run);
      if (joined && "status" in found && found.status === 404) {
        census = await discover();
        found = await resolveJournal(home, run);
      }
    }
    return "path" in found ? found : aguiRunError(found.status, census);
  }
  const mode = readOnly ? "ro" : "rw";
  const redaction = () => `${literalsEpoch}.${seen.size}`;
  const weakEtag = (url: URL, body: string) =>
    `W/"${literalsEpoch}:${mode}:${createHash("sha256").update(`${projectsNow().current}\0${url.search}\0${body}`).digest("base64url").slice(0, 27)}"`;
  const cached = (req: Request, etag: string, body: () => string): Response => {
    const headers = { etag, "cache-control": "no-store" };
    const known = (req.headers.get("if-none-match") ?? "").split(",").map((t) => t.trim().replace(/^W\//, ""));
    if (storing === 0 && known.includes(etag.slice(2))) return new Response(null, { status: 304, headers });
    return new Response(body(), { headers: { ...headers, "content-type": "application/json" } });
  };
  const remember = <T>(map: Map<string, T>, key: string, value: T): T => {
    if (map.size >= SNAPSHOTS_KEPT && !map.has(key)) map.clear();
    map.set(key, value);
    return value;
  };
  const stampOf = async (paths: string[], since = Infinity): Promise<string> => {
    let newer = false;
    const parts = await Promise.all(paths.map((p) => stat(p).then((s) => { newer ||= s.mtimeMs >= since; return `${p}:${s.mtimeMs}:${s.size}`; }, () => `${p}:-`)));
    return newer ? "" : parts.join("|");
  };
  const lookups = new Map<string, { at: number; found: Promise<string | null> }>();
  const lookUp = (key: string, find: () => Promise<string | null>): Promise<string | null> => {
    const held = lookups.get(key), t = performance.now();
    if (held && t - held.at < LOOKUP_TTL_MS) return held.found;
    if (lookups.size >= LOOKUPS_KEPT) lookups.clear();
    const found = find().catch(() => null);
    lookups.set(key, { at: t, found });
    return found;
  };
  const fleetPaths = async (fleet: Fleet): Promise<string[]> => {
    const home = env.HOME || homedir(), proc = procRootOf(env), store = t3StoreFile(env);
    const dirs = [join(home, ".claude", "sessions")];
    const paths = [...dirs, ...(store ? [store] : [])];
    let journals: ReturnType<typeof resolveJournals> | undefined;
    await Promise.all(fleet.sessions.map(async (r) => {
      const doc = await lookUp(`doc:${r.name}`, () => findDoc(env.HANDOVER_DIR || "", r.name));
      if (doc) paths.push(doc);
      if (r.pid !== null) paths.push(...dirs.map((d) => join(d, `${r.pid}.json`)), ...(proc ? [join(proc, String(r.pid), "cmdline")] : []));
      const run = r.run;
      const journal = run ? await lookUp(`run:${run}`, async () => {
        journals ??= resolveJournals(home, fleet.sessions.map((s) => s.run));
        const found = (await journals).get(run);
        return found && "path" in found ? found.path : null;
      }) : null;
      if (journal) paths.push(...(await sessionFiles(journal)).paths);
    }));
    return paths.sort();
  };
  type FleetSnap = { fleet: Fleet; paths: string[]; stamp: string; at: number; checked: number; restUntil: number; asOf: number };
  let fleetSnap: FleetSnap | null = null;
  /** The first reading after a start opens every running session's log from its beginning; once it ended, also without a list, nobody gets the last known one. */
  let fleetRead = false;
  let fleetSnapRun: Promise<FleetSnap> | null = null;
  const readSnapshot = async (): Promise<FleetSnap> => {
    const held = fleetSnap, t = performance.now();
    if (held && t - held.checked < (opts.fleetTtlMs ?? FLEET_TTL_MS)) return held;
    const checkedAt = now();
    const same = !!held?.stamp && (await stampOf(held.paths)) === held.stamp;
    if (held && same && t - held.at < (opts.fleetMaxAgeMs ?? FLEET_MAX_AGE_MS)) {
      held.checked = t;
      held.asOf = checkedAt;
      return held;
    }
    if (held && !same && t < held.restUntil) return held;
    const started = Date.now() - 1;
    const fleet = await fleetOnce();
    const paths = await fleetPaths(fleet);
    const stamp = await stampOf(paths, started), done = performance.now();
    const rest = Math.min(FLEET_REST_PER_BUILD * (done - t), FLEET_MAX_AGE_MS);
    const snap = { fleet, paths, stamp, at: t, checked: done, restUntil: rest > FLEET_TTL_MS ? done + rest : 0, asOf: fleet.generatedAt };
    fleetSnap = fleet.census === "unavailable" ? null : snap;
    fleetRead = true;
    return snap;
  };
  type Served = { from: unknown; redaction: string; body: string; etag: string };
  const fleetServed = new Map<string, Served>();
  async function fleetRoute(req: Request): Promise<Response> {
    const url = new URL(req.url);
    if (url.searchParams.get("part") === "chiefs") return json(redactOut(await chiefsOnce()));
    const reading = (fleetSnapRun ??= readSnapshot().finally(() => { fleetSnapRun = null; }));
    const last = lastOf.get("fleet")!, old = fleetRead ? null : last.read(lastAbout(), undefined);
    if (old && !(await soon(reading))) return new Response(old.body, { headers: { "content-type": "application/json", "cache-control": "no-store", "x-himmel-age-ms": String(now() - Date.parse(old.at)) } });
    const { fleet, asOf } = await reading;
    const key = url.search;
    let hit = fleetServed.get(key);
    if (!hit || hit.from !== fleet || hit.redaction !== redaction()) {
      const body = maskLiterals(JSON.stringify(fleet));
      hit = remember(fleetServed, key, { from: fleet, redaction: redaction(), body, etag: weakEtag(url, body.replace(`"generatedAt":${fleet.generatedAt}`, "")) });
      if (fleet.census === "ok") last.write({ of: lastAbout(), version: "", at: new Date(asOf).toISOString(), times: {}, took: 0, body });
    }
    const { etag, body } = hit;
    const res = cached(req, etag, () => body);
    res.headers.set("x-himmel-age-ms", String(now() - asOf));
    return res;
  }
  let chiefsHeld: { at: number; read: Promise<Chiefs> } | null = null;
  function chiefsOnce(): Promise<Chiefs> {
    const t = performance.now();
    if (chiefsHeld && t - chiefsHeld.at < FLEET_MAX_AGE_MS) return chiefsHeld.read;
    const held = { at: t, read: readChiefs({ script: fleetScript, env }) };
    chiefsHeld = held;
    void held.read.then((c) => { if (c.census === "unavailable" && chiefsHeld === held) chiefsHeld = null; });
    return held.read;
  }
  const boardServed = new Map<string, Served & { stamp: string }>();
  async function boardRoute(req: Request, doc: string): Promise<Response> {
    const url = new URL(req.url);
    const board = `${doc.replace(/\.md$/, "")}.board.json`;
    const linked = await lstat(board).then((s) => (s.isSymbolicLink() ? ":link" : ""), () => "");
    const stamp = await stampOf([doc, board, sectionsPathOf(doc)]) + linked;
    const key = `${doc}\0${url.search}`;
    let hit = boardServed.get(key);
    if (!hit || hit.stamp !== stamp || hit.redaction !== redaction()) {
      const [r, { sections, error: sections_error }] = await Promise.all([readBoardFile(doc), readSectionsFile(doc)]);
      const extra = { sections, ...(sections_error ? { sections_error } : {}) };
      if (!r) return json(scrub({ error: "no board file for this chief", ...extra }, (v) => redactOut(v)), 503);
      const body = JSON.stringify(scrub({ ...(r.body as object), ...extra }, (v) => redactOut(v)));
      hit = remember(boardServed, key, { from: null, stamp, redaction: redaction(), body, etag: weakEtag(url, body) });
    }
    const { etag, body } = hit;
    return cached(req, etag, () => body);
  }
  const STATUS_SETTINGS = ["HIMMEL_STATUS_OPERATOR_VIEW", "HANDOVER_DIR", "HIMMEL_BUCKET_DIR", "TICKET_STATUS_STATE_DIR", "JIRA_BASE_URL"];
  let statusEnvHeld: { at: number; env: Env } | null = null;
  const statusEnv = (): Env => {
    const t = performance.now();
    if (statusEnvHeld && t - statusEnvHeld.at < 5_000) return statusEnvHeld.env;
    const merged = mergedSettings(stationRoot(trackerRoot), env);
    statusEnvHeld = { at: t, env: { ...senv(), ...Object.fromEntries(STATUS_SETTINGS.filter((k) => merged[k]).map((k) => [k, merged[k]])) } };
    return statusEnvHeld.env;
  };
  /** The project this page is about: the folder it was started in, unless that is Himmel itself. */
  const statusRepo = (() => {
    const own = opts.projectRoot ?? (opts.root ? "" : process.cwd());
    const top = own && gitCommonDir(own) ? stationRoot(own) : "";
    return top && gitCommonDir(own) !== gitCommonDir(root) ? top : env.HIMMEL_REPO || stationRoot(root);
  })();
  const status = createStatusReader({ env, senv: statusEnv, repo: statusRepo, project: trackerRoot, now, redact: (s) => String(redactOut(s)) });
  const changed = new Map<string, { content: string; at: string }>();
  const statusServed = new Map<string, Served>();
  const lastStatus = keptStatus(env.HOME, now, secretLiterals, !readOnly);
  const jiraBase = (): string | null => {
    try { const u = new URL(statusEnv().JIRA_BASE_URL ?? ""); return /^https?:$/.test(u.protocol) ? (u.origin + u.pathname).replace(/\/+$/, "") : null; } catch { return null; }
  };
  /** The last known state for a page without content, when the fresh one is slow; else the fresh one. */
  async function statusOf(req: Request, about: string, version?: string): Promise<Response | StatusModel> {
    const old = req.headers.has("x-himmel-last-known") ? lastStatus.read(about, version) : null;
    if (!old) return status.read(version);
    if (old.took < SLOW_STATUS_MS) {
      const reading = status.read(version);
      if (await soon(reading)) return reading;
    }
    return new Response(old.body, { headers: { "content-type": "application/json", "cache-control": "no-store", "x-himmel-last-known": old.at, "x-himmel-sources-at": JSON.stringify(old.times) } });
  }
  const lastOf = new Map(["toolhealth", "cost", "judges", "fleet"].map((view) => [view, keptStatus(env.HOME, now, secretLiterals, !readOnly, view)]));
  const lastAbout = (): string => JSON.stringify([projectsNow().current, trackerRoot, operatorViewOn(statusEnv()), jiraBase()]);
  /** Answers of Judges for which one of the readings failed; the body does not say so. */
  const partial = new WeakSet<Response>();
  /** The whole view without a choice of its own: the last known answer for a page without content when the fresh one is slow. The fresh one goes on, and the page's next question gets it. */
  async function lastOrFresh(req: Request, view: string, answer: () => Promise<Response>): Promise<Response> {
    if (new URL(req.url).search) return answer();
    const kept = lastOf.get(view)!, about = lastAbout(), from = now();
    const old = req.headers.has("x-himmel-last-known") ? kept.read(about, undefined) : null;
    const fresh = answer().then(async (r) => {
      const body = r.status === 200 ? await r.clone().text() : "";
      if (body && !partial.has(r) && isWhole(JSON.parse(body))) kept.write({ of: about, version: "", at: new Date(now()).toISOString(), times: {}, took: now() - from, body });
      return r;
    });
    if (!old || await soon(fresh)) return fresh;
    return new Response(old.body, { headers: { "content-type": "application/json", "cache-control": "no-store", "x-himmel-last-known": old.at } });
  }
  /** Only a whole answer about the running version is kept. */
  function keepStatus(of: string, model: StatusModel, times: Record<string, string>, body: string): void {
    const version = model.version?.name ?? "";
    if (version !== (status.running() ?? "") || model.sources.github.state === "reading" || model.owed?.reading) return;
    lastStatus.write({ of, version, at: model.generatedAt, times, took: status.took(), body });
  }
  async function statusRoute(req: Request): Promise<Response> {
    const url = new URL(req.url), part = url.searchParams.get("part"), version = url.searchParams.get("version") ?? undefined;
    try {
      if (part === "needs") return json(redactOut(await status.needs()));
      if (part === "follow") return json(redactOut(readFollow(env, url.searchParams.get("pr") ?? "")));
      if (part === "start") return json(redactOut(await readStart(env, projectsNow(), await status.read(), (s) => noPaths(String(redactOut(s))))));
      if (part === "ticket") {
        const more = await status.ticket(url.searchParams.get("t") ?? "");
        if (more && !existsSync(join(opts.aguiDist ?? AGUI_DIST, "embed.js"))) delete more.agents;
        return more ? json(redactOut(more)) : json({ error: "no such ticket" }, 404);
      }
      if (part === "history") {
        const senv = statusEnv(), copy = jiraCopy(senv, trackerRoot);
        if (!copy || trackerKind(senv, trackerRoot, true) !== "jira") return json({ error: "this project's tracker is not Jira" }, 403);
        const got = await readHistory(url.searchParams.get("t") ?? "", { env: senv, project: copy.project, cwd: root, bin: jiraBin(env, [root, env.HIMMEL_REPO || stationRoot(root)]) });
        return json(redactOut(got.body), got.status);
      }
      if (part === "closed") { const body = maskLiterals(JSON.stringify(await status.closed(version))); return cached(req, weakEtag(url, body), () => body); }
      if (part !== null) return json({ error: "no such part" }, 400);
      const about = JSON.stringify([projectsNow().current, trackerRoot, operatorViewOn(statusEnv()), jiraBase()]);
      const model = await statusOf(req, about, version);
      if (model instanceof Response) return model;
      const base = jiraBase(), held = [redaction(), projectsNow().current, base].join("\0");
      let hit = statusServed.get(url.search);
      if (!hit || hit.from !== model || hit.redaction !== held) {
        const { generatedAt, ...rest } = model;
        const sources = Object.fromEntries(Object.entries(model.sources).map(([id, { at: _at, ...s }]) => [id, s]));
        const steady = maskLiterals(JSON.stringify({ ...rest, sources }));
        const shown = model.version?.name ?? url.search, content = weakEtag(new URL(url.pathname, url), steady + base);
        let last = changed.get(shown);
        if (last?.content !== content) last = remember(changed, shown, { content, at: generatedAt });
        const body = JSON.stringify({ ...JSON.parse(steady), generatedAt, changedAt: last.at, sources: model.sources, jiraBase: base });
        hit = remember(statusServed, url.search, { from: model, redaction: held, body, etag: weakEtag(url, steady + base + last.at) });
      }
      const { etag, body } = hit, times = Object.fromEntries(Object.entries(model.sources).flatMap(([id, s]) => (s.at ? [[id, s.at]] : [])));
      keepStatus(about, model, times, body);
      const res = cached(req, etag, () => body);
      res.headers.set("x-himmel-sources-at", JSON.stringify(times));
      return res;
    } catch (e) {
      if (e instanceof UnknownVersion) return json({ error: "no such version" }, 400);
      throw e;
    }
  }
  let judgesInFlight: Promise<{ body: string; etag: string; clean: boolean }> | null = null;
  let judgesServed: { stamp: string; key: string; body: string; etag: string } | null = null;
  const judgesDbStamp = async (file: string): Promise<string> =>
    stateDbJudgesWatermark(Database, file) ?? `db:raw:${await judgesFilesStamp([file, `${file}-wal`])}`;
  async function judgesRoute(req: Request): Promise<Response> {
    const url = new URL("/api/judges", req.url);
    const cli = env.CONFIG_UI_JUDGES_CLI || join(env.HIMMEL_REPO || stationRoot(root), "scripts", "state", "verdicts.mjs");
    const t3 = t3File(env);
    const dbFile = judgesDbFile(env);
    const faultsFile = join(stateDir, "judge-faults.json");
    const keyOf = (jb: string | null) => `${cli}\0${jb ?? ""}\0${redaction()}\0${projectsNow().current}`;
    const snap = async () => {
      const [t3s, dbs, files] = await Promise.all([
        judgesT3Stamp(t3),
        judgesDbStamp(dbFile),
        judgesFilesStamp([faultsFile, cli]),
      ]);
      return { t3: t3s, db: dbs, files, full: `${t3s}|${dbs}|${files}` };
    };
    const fpBefore = await snap();
    const keyBefore = keyOf(jiraBase());
    if (judgesServed && judgesServed.stamp === fpBefore.full && judgesServed.key === keyBefore) {
      return cached(req, judgesServed.etag, () => judgesServed.body);
    }
    const read = async () => {
      let allOk = true;
      const baseRun = spawnJudges(cli, env);
      const run: JudgesRead = async (args) => {
        const r = await baseRun(args);
        if (!r.ok) allOk = false;
        return r;
      };
      await run(["threads", t3]);
      const dbBeforeRead = await judgesDbStamp(dbFile);
      const res = await readJudges(run);
      const data = redactOut({ ...res, faults: readFaults(faultsFile) });
      const jb = jiraBase();
      const body = JSON.stringify({ ...data, jiraBase: jb });
      const etag = weakEtag(url, body);
      const fpAfter = await snap();
      const keyAfter = keyOf(jb);
      const clean = allOk && res.state !== "error" && (res.state !== "ok" || res.numbers !== null);
      judgesServed = clean && fpBefore.t3 === fpAfter.t3 && dbBeforeRead === fpAfter.db && fpBefore.files === fpAfter.files && keyBefore === keyAfter
        ? { stamp: fpAfter.full, key: keyAfter, body, etag }
        : null;
      return { body, etag, clean };
    };
    const { body, etag, clean } = await (judgesInFlight ??= read().finally(() => { judgesInFlight = null; }));
    const res = cached(req, etag, () => body);
    if (!clean) partial.add(res);
    return res;
  }
  async function vaultRoute(ask: URLSearchParams, path: string): Promise<Response> {
    const at = ask.get("at");
    const typed = at || path === "/api/folders" ? listFolders(env, at) : null;
    if (typed && "error" in typed) return json(typed, 400);
    if (path === "/api/folders") return json(typed);
    const { current, list } = projectsNow();
    const project = list.find((p) => p.name === (ask.get("project") ?? current));
    if (!project) return json({ error: "no such project" }, 404);
    const r = await runChild(["node", himmelctl, "vault", "list", ...(typed ? [typed.at] : []), "--json"], { cwd: project.path, env, timeoutMs: reprobeMs });
    if (r.rc !== 0) return json({ error: "The vaults on this computer could not be read." }, 503);
    const found = JSON.parse(r.stdout);
    return json({ ...found, home: env.HOME, vaults: withFolders(found.vaults) });
  }
  const gated = new WeakSet<Request>();
  /** Who asks: the operator, or somebody with the sign-in that may only look. Nobody else gets in. */
  function admit(req: Request): { session: boolean; looking: boolean } | Response {
    const session = auth.session(req.headers.get("cookie")) !== null, key = req.headers.get("x-himmel-token");
    if (session || holds(key)) return { session, looking: false };
    if (!looks(env, key, now(), opts.lookOn ?? lookOn)) return new Response("unauthorized", { status: 401 });
    return mayLook(req) ? { session, looking: true } : new Response("this sign-in may only look", { status: 403 });
  }
  async function route(req: Request): Promise<Response> {
    const origin = `http://${LOOPBACK}:${server.port}`;
    if (req.headers.get("host") === `localhost:${server.port}` && req.method === "GET" && !new URL(req.url).pathname.startsWith("/api/")) {
      const { pathname, search } = new URL(req.url);
      return new Response(null, { status: 307, headers: { location: origin + pathname + search, "cache-control": "no-store" } });
    }
    if (req.headers.get("host") !== `${LOOPBACK}:${server.port}`) return new Response("bad host", { status: 403 });
    if (opts.readOnly && req.method !== "GET" && req.method !== "HEAD") return new Response("read-only: this config UI was started with --read-only and refuses every write", { status: 403 });
    const path = new URL(req.url).pathname;
    if (path === "/api/login" || path === "/api/logout") return loginRoute(req, path, origin);
    if (path === "/api/fleet-token") {
      if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
      if (auth.session(req.headers.get("cookie")) === null) return new Response("unauthorized", { status: 401 });
      const from = req.headers.get("origin");
      if (from !== null && from !== origin) return new Response("bad origin", { status: 403 });
      bump();
      return new Response(JSON.stringify({ token: newToken() }), { headers: { "content-type": "application/json", "cache-control": "no-store", "referrer-policy": "no-referrer" } });
    }
    if (path.startsWith("/api/")) {
      const signedAt = loginStamp(), who = admit(req);
      if (who instanceof Response) return who;
      const { session, looking } = who;
      signedIn.set(req, false);
      bump();
      if (req.method === "GET" && path === "/api/mode") return new Response(JSON.stringify({ readOnly: looking || !!opts.readOnly }), { headers: { "content-type": "application/json", "cache-control": "no-store", "x-himmel-session": session ? "1" : "0" } });
      await freshLiterals();
      signedIn.set(req, storeUnread());
      if (!literalsKnown) {
        const res = json({ error: literalsFailed
          ? "not ready yet: the secrets read failed. Check that bash is on PATH and the system keyring is running and unlocked (himmel-secrets status), and that the files holding your secrets can be read, then reload this page."
          : "not ready yet: the keyring has not answered. Reload this page in a few seconds; if this stays, unlock or restart the system keyring." }, 503);
        res.headers.set("retry-after", "2");
        return res;
      }
      if (!(await awaitList())) return json({ error: NOT_CURRENT }, 503);
      if (path !== "/api/setup") gated.add(req);
      if (req.method === "GET" && path === "/api/projects") {
        const { current, list } = projectsNow();
        return json({ current, projects: await Promise.all(list.map(async (p) => { const s = summarize(p, p.name === current, loadFeed(env, list, p.name)); return { ...s, protected: await isProtected(env, p.path), broken: redactOut(s.broken), notes: redactOut(s.notes) }; })) });
      }
      const other = req.method === "GET" && path === "/api/feed" ? new URL(req.url).searchParams.get("project") : null;
      if (other && other !== projectsNow().current) {
        const c = loadFeed(env, projectsNow().list, other);
        return c ? feedBody(c.body) : json({ state: "not-checked", project: other }, 404);
      }
      if (req.method === "GET" && path === "/api/feed") {
        return feedRoute(req, looking);
      }
      if (path === "/api/tool-health") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return lastOrFresh(req, "toolhealth", async () => {
          const { status, body } = await toolHealthRunner.read(env, env.HIMMEL_REPO || stationRoot(root), new URL(req.url).searchParams, now());
          return json(redactOut(body), status);
        });
      }
      if (path === "/api/agent-setup") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const scanEnv = env.HIMMEL_REPO ? env : { ...env, HIMMEL_REPO: stationRoot(root) };
        return json(redactOut(scanAgentSetup(scanEnv, now())));
      }
      if (path === "/api/rag-eval") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(readRagEvalRows(env)));
      }
      if (path === "/api/tool-inventory") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const scanEnv = env.HIMMEL_REPO ? env : { ...env, HIMMEL_REPO: stationRoot(root) };
        return json(redactOut(await answeredInventory(scanEnv, now(), new URL(req.url).searchParams.get("rescan") === "1")));
      }
      if (path === "/api/rebuild-stale") {
        if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
        if (req.headers.get("origin") !== origin) return new Response("bad origin", { status: 403 });
        if (req.headers.get("content-type") !== "application/json") return new Response("json only", { status: 415 });
        const repo = env.HIMMEL_REPO || stationRoot(root);
        const script = join(repo, "scripts/himmel-update.sh");
        if (!existsSync(script)) return json({ error: "Updater missing from checkout" }, 404);
        const lock = acquireLock(rebuildLockPath);
        if ("busy" in lock) return json({ error: lock.busy }, 409);
        if (lockLive(lockPath)) { lock.release(); return json({ error: "another action is running" }, 409); }
        const scope = opts.noIdle && Bun.which("systemd-run", { PATH: env.PATH ?? "" }) ? ["systemd-run", "--user", "--scope", "--collect", "--quiet", "--"] : [];
        const argv = [...scope, process.execPath, join(import.meta.dir, "rebuild-run.ts"), script, auditPath, rebuildLockPath, lock.token];
        try {
          const child = spawn(argv[0], argv.slice(1), { cwd: repo, env: withoutGitEnv(env), detached: true, stdio: ["ignore", "pipe", "ignore"] });
          const started = new Promise<boolean>((done) => {
            const late = setTimeout(() => done(false), Number(env.CONFIG_UI_START_MS) || 10_000);
            const settled = (ok: boolean) => { clearTimeout(late); done(ok); };
            child.stdout?.once("data", (d) => settled(String(d).startsWith("started\n")));
            child.once("close", () => settled(false));
            child.once("error", () => settled(false));
          });
          child.once("error", lock.release);
          child.once("exit", () => {
            const settle = () => { if (groupAlive(child.pid ?? 0)) setTimeout(settle, 200).unref(); else lock.release(); };
            settle();
          });
          if (!child.pid) { lock.release(); return json({ error: "Could not start updater" }, 500); }
          lock.setGroup(child.pid);
          const ran = await started;
          child.stdout?.destroy();
          child.unref();
          if (!ran) {
            try { process.kill(-child.pid, "SIGKILL"); } catch { }
            return json({ error: "Could not start updater" }, 500);
          }
          return json({ started: "rebuild-stale", note: "Updater started. It can put a rebuild off; if the banner stays, read the update log under ~/.himmel/logs." }, 202);
        } catch {
          lock.release();
          return json({ error: "Could not start updater" }, 500);
        }
      }
      if (path === "/api/health") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const [bank, monitoring, stateHealth, freshness] = await Promise.all([
          Promise.resolve(readBank(env)),
          readMonitoring(env),
          readStateHealth(env.HIMMEL_REPO || stationRoot(root), env),
          readFreshness(env.HIMMEL_REPO || stationRoot(root), env),
        ]);
        return json(redactOut({ bank, monitoring, stateHealth, freshness, promptCache: readPromptCache(env), mode: readMode(root, mergedSettings(root, env)) }));
      }
      if (path === "/api/bank") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(readQuota(env, now())));
      }
      if (path === "/api/rollup") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        if (!operatorViewOn(statusEnv())) return json({ state: "off" });
        return json(redactOut(await readRollupWithJob(env, join(env.HIMMEL_REPORT_CADENCE_ROOT ?? root, "scripts", "eval", "rollup-cadence.sh"))));
      }
      if (path === "/api/layers") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(layersOf(env));
      }
      if (path in FLEET_HEALTH) {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(await FLEET_HEALTH[path]()));
      }
      if (path === "/api/checks") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(await readChecks(env, statusRepo, now())));
      }
      if (path === "/api/judges" || path === "/api/judges/paper") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        if (path === "/api/judges") return lastOrFresh(req, "judges", () => judgesRoute(req));
        const run = spawnJudges(env.CONFIG_UI_JUDGES_CLI || join(env.HIMMEL_REPO || stationRoot(root), "scripts", "state", "verdicts.mjs"), env);
        const paper = await readJudgePaper(run, new URL(req.url).searchParams.get("id") ?? "");
        return paper ? json(redactOut(paper)) : json({ error: "no such paper" }, 404);
      }
      if (path === "/api/status") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return statusRoute(req);
      }
      if (path === "/api/cost") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const day = new URL(req.url).searchParams.get("day") || undefined;
        if (day && !/^\d{4}-\d{2}-\d{2}$/.test(day)) return new Response("bad day", { status: 400 });
        return lastOrFresh(req, "cost", async () => json(redactOut(await readCostAsync(env, day))));
      }
      if (path === "/api/reviewers") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        if (!operatorViewOn(statusEnv())) return json({ state: "off" });
        const common = env.CR_LEDGER ? "" : gitCommonDir(root);
        return json(redactOut(await readReviewers(env, { crLedger: common ? join(common, "cr-critic-scores.jsonl") : "", now })));
      }
      if (path === "/api/agui/fleet") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return fleetRoute(req);
      }
      if (path === "/api/agui/board" || path === "/api/agui/brief") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const q = new URL(req.url).searchParams, board = path.endsWith("board");
        const name = q.get(board ? "console" : "worker");
        if (!validName(name)) return new Response(board ? "bad chief" : "bad worker", { status: 400 });
        const doc = await findDoc(env.HANDOVER_DIR || "", name);
        if (!doc) return new Response("no such doc", { status: 404 });
        if (!board) return new Response(String(scrub(readFileSync(doc, "utf8").slice(0, 200_000), (v) => redactOut(v))), { headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
        return boardRoute(req, doc);
      }
      if (path.startsWith("/api/agui/")) {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const run = path.slice("/api/agui/".length);
        const found = await resolveAguiRun(run);
        if ("status" in found) return new Response(found.body, { status: found.status, headers: { "cache-control": "no-store" } });
        active++;
        const body = guardStream(journalStream(found.path, {
          threadId: run, pollMs: opts.aguiPollMs ?? AGUI_POLL_MS, idleMs: opts.aguiIdleMs ?? AGUI_IDLE_MS, maxMs: opts.aguiMaxMs ?? AGUI_MAX_MS,
          redact: (v) => redactOut(v),
          onClose: () => { active--; if (deferred && active === 0) { deferred = false; bump(); } },
        }), signedAt);
        return new Response(body, { headers: { "content-type": "text/event-stream", "cache-control": "no-store" } });
      }
      if (path === "/api/setup") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const state = await setupState({ ...setupOpts, ...accountOpts });
        if (state.choices.forge.error) state.choices.forge.error = redactOut(state.choices.forge.error);
        return json(state);
      }
      if (path === "/api/setup/remote" && req.method === "GET") {
        remoting ??= remoteSetup({ env, script: env.CONFIG_UI_REMOTE_SETUP || join(stationRoot(root), "scripts", "remote-setup", "remote-setup.sh"), cwd: env.CONFIG_UI_REMOTE_SETUP ? root : stationRoot(root), timeoutMs: opts.remoteTimeoutMs ?? REMOTE_TIMEOUT_MS, redact: redactOut })
          .finally(() => { remoting = null; });
        return remoting.then((b) => json(b), () => json({ unavailable: { kind: "spawn" } }));
      }
      if (path === "/api/keys" && req.method === "GET") return keysGet(new URL(req.url).searchParams.get("project"));
      if (path === "/api/step" && req.method === "GET") { const r = steps.read(new URL(req.url).searchParams.get("run")); return json(redactOut(r.body), r.status); }
      if (/^\/api\/(settings(\/history)?|vault|folders)$/.test(path) && req.method === "GET") return settingsGet(path, new URL(req.url).searchParams, session);
      const read = req.method === "GET" && settingReads[path];
      if (read) { const r = await read(); return json(redactOut(r.body), r.status); }
      if (!POSTS.has(path)) return new Response("not found", { status: 404 });
      if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
      if (req.headers.get("origin") !== origin) return new Response("bad origin", { status: 403 });
      if ((req.headers.get("content-type") || "").split(";")[0].trim().toLowerCase() !== "application/json") return new Response("json only", { status: 415 });
      if (lockLive(rebuildLockPath)) return json({ error: "a rebuild is running" }, 409);
      const text = await req.text();
      if (text.length > MAX_BODY) return json({ error: "body too large" }, 413);
      let b: unknown;
      try { b = JSON.parse(text); } catch { return json({ error: "bad json" }, 400); }
      if (!b || typeof b !== "object" || Array.isArray(b)) return json({ error: "bad json" }, 400);
      if (path === "/api/step/preview" || path === "/api/step/run") return stepRoute(path, b as Record<string, unknown>, session);
      if (path === "/api/settings") return settingsRoute((b as Record<string, unknown>).project, b as Record<string, unknown>, session);
      const write = settingWrites[path];
      if (write) return write(b as Record<string, unknown>, session);
      if (path === "/api/setup/secret") return setupWriteRoute(() => testForgotten(secretWrite(b as Record<string, unknown>, { ...setupOpts, serviceMode: !!opts.noIdle, session })));
      if (path === "/api/setup/telegram-group") return setupWriteRoute(() => telegramGroupWrite(b as Record<string, unknown>, { env, home: setupOpts.home }, session));
      if (path === "/api/setup/account") return setupWriteRoute(() => accountCreate(b as Record<string, unknown>, accountOpts));
      if (path === "/api/setup/verify") return verifyRoute();
      if (path === "/api/preview") return previewRoute(b as Record<string, unknown>);
      let started = false;
      const res = await runRoute(b as Record<string, unknown>, () => { started = true; });
      if (started) dropFeed();
      return res;
    }
    if (req.method === "GET" && path === "/agui") return new Response(null, { status: 308, headers: { location: "/agui/" } });
    if (req.method === "GET" && path.startsWith("/agui/")) return aguiFile(opts.aguiDist ?? AGUI_DIST, path, opts.aguiWeb ?? AGUI_WEB);
    if (req.method === "GET" && path === "/ui-names.json") return new Response(readFileSync(UI_NAMES_PATH), { headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" } });
    const file = STATIC[path];
    if (req.method === "GET" && file) return new Response(readFileSync(join(publicRoot, file[0])), { headers: { "content-type": file[1], "cache-control": "no-store" } });
    return new Response("not found", { status: 404 });
  }
  const server = Bun.serve({
    hostname: LOOPBACK,
    idleTimeout: IDLE_TIMEOUT_S,
    port: opts.port ?? 0,
    maxRequestBodySize: MAX_BODY,
    async fetch(req) {
      let res: Response;
      active++;
      const epoch = literalsEpoch, seenThen = seen.size;
      try {
        const out = await route(req);
        res = gated.has(req) ? await maskAgain(out, epoch, seenThen, req.method !== "GET" && new URL(req.url).pathname !== "/api/preview" && (out.ok || out.status >= 500)) : out;
      } catch { res = json({ error: "internal error" }, 500); }
      finally { active--; if (deferred && active === 0) { deferred = false; bump(); } }
      res = await zipped(req, res);
      if (literalsKnown && signedIn.has(req)) res.headers.set("x-himmel-key-store", signedIn.get(req) || storeUnread() ? "unread" : "read");
      for (const [k, v] of Object.entries(SECURITY_HEADERS)) res.headers.set(k, v);
      return res;
    },
  });
  bump();
  return { server, port: server.port, token, stop: () => { clearTimeout(idle); server.stop(true); } };
}

/** Status once Himmel is set up for a project (or a chief works here), else the page where the set-up is finished. */
export const landingOf = (env: Env): "status" | "config" => (chiefPresent(env) || givenPaths(env).length ? "status" : "config");
export function launchUrl(base: string, token: string, o: { landing: "status" | "config"; agui?: string }): string {
  if (o.agui) return `${base}/agui/#t=${token}${o.agui === "fleet" ? "" : `&run=${o.agui}`}`;
  return `${base}/#t=${token}&page=${o.landing}`;
}

export function rebuildAguiIfStale(log: (m: string) => void, dist = AGUI_DIST, web = AGUI_WEB): void {
  if (existsSync(join(dist, "index.html")) && !aguiStale(dist, web)) return;
  if (isPrefixReadOnly(dist, web)) throw new Error(`the AG-UI install prefix is read-only (${web})`);
  const lock = acquireAguiBuildLock(dist);
  if ("busy" in lock) throw new Error(`could not lock the AG-UI build: ${lock.busy}`);
  try {
    if (existsSync(join(dist, "index.html")) && !aguiStale(dist, web)) return;
    log("himmelctl: ui: rebuilding the AG-UI page");
    try {
      buildAgui(web);
    } catch {
      log("himmelctl: ui: the AG-UI build failed; reinstalling its packages once and retrying");
      buildAgui(web, "--force");
    }
  } finally {
    try { lock.release(); } catch { }
  }
}

function buildAgui(web: string, ...how: string[]): void {
  execFileSync("bun", ["install", ...how, "--frozen-lockfile"], { cwd: web, stdio: ["ignore", 2, 2] });
  execFileSync("bun", ["run", "build"], { cwd: web, stdio: ["ignore", 2, 2] });
  try { recordUiBuild(web); } catch (e) { console.error(`himmelctl: ui: the page is built, but what it was built from could not be noted: ${(e as Error).message}`); }
}

type DistBefore = { state: "absent" } | { state: "dir"; entries: Set<string> } | { state: "error"; reason: string };

type DistStat = { isDirectory(): boolean; isSymbolicLink?: () => boolean };

function probeDistBefore(dist: string, stat: (p: string) => DistStat = lstatSync): DistBefore {
  let st: DistStat;
  try {
    st = stat(dist);
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return { state: "absent" };
    return { state: "error", reason: (e as Error).message };
  }
  if (st.isSymbolicLink?.()) {
    try {
      st = statSync(dist);
    } catch (e) {
      return { state: "error", reason: (e as Error).message };
    }
  }
  if (!st.isDirectory()) return { state: "error", reason: `${dist} is not a directory` };
  try {
    return { state: "dir", entries: new Set(readdirSync(dist)) };
  } catch (e) {
    return { state: "error", reason: (e as Error).message };
  }
}

function cleanPartialDist(dist: string, before: { state: "absent" } | { state: "dir"; entries: Set<string> }): void {
  try {
    if (before.state === "absent") {
      rmSync(dist, { recursive: true, force: true });
      return;
    }
    for (const name of readdirSync(dist)) {
      if (!before.entries.has(name)) rmSync(join(dist, name), { recursive: true, force: true });
    }
  } catch { }
}

function runFirstUseBuild(log: (m: string) => void, dist: string, web: string, stat: (p: string) => DistStat = lstatSync): void {
  if (isAguiBuilt(dist)) return;
  const before = probeDistBefore(dist, stat);
  if (before.state === "error") {
    log(`himmelctl: ui: skipped first-use AG-UI build (${before.reason}); the server starts without it`);
    return;
  }
  const hadPage = before.state === "dir" && existsSync(join(dist, "index.html"));
  if (before.state === "dir" && !hadPage && before.entries.has(".agui-sources")) {
    try { rmSync(join(dist, ".agui-sources"), { force: true }); before.entries.delete(".agui-sources"); } catch { }
  }
  log("himmelctl: ui: building the AG-UI page (first use, about a minute)");
  try {
    buildAgui(web);
  } catch (e) {
    log(`himmelctl: ui: building the AG-UI page failed (${(e as Error).message}); the server starts without it. Build it by hand: ${BUILD_STEP}`);
    if (!hadPage && !isAguiBuilt(dist)) cleanPartialDist(dist, before);
  }
}

const READONLY_PREFIX_MSG = (web: string) =>
  `himmelctl: ui: the AG-UI page is not built and the install prefix is read-only (${web}); install himmel in a writable directory or have the prefix owner build it`;

export function buildAguiIfMissing(log: (m: string) => void, dist = AGUI_DIST, web = AGUI_WEB, stat: (p: string) => DistStat = lstatSync): void {
  if (isAguiBuilt(dist)) return;
  if (isPrefixReadOnly(dist, web)) { log(READONLY_PREFIX_MSG(web)); return; }
  let lock: Lock | { busy: string };
  try {
    lock = acquireAguiBuildLock(dist);
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    log(code === "EACCES" || code === "EPERM" || code === "EROFS"
      ? READONLY_PREFIX_MSG(web)
      : `himmelctl: ui: building the AG-UI page failed (${(e as Error).message}); the server starts without it. Build it by hand: ${BUILD_STEP}`);
    return;
  }
  if ("busy" in lock) {
    log(`himmelctl: ui: skipped first-use AG-UI build (${lock.busy}); the server starts without it`);
    return;
  }
  try { runFirstUseBuild(log, dist, web, stat); } finally { try { lock.release(); } catch { } }
}

async function readPassword(): Promise<string> {
  const tty = process.stdin.isTTY;
  const ask = async (prompt: string) => {
    if (tty) process.stderr.write(prompt);
    for await (const line of console) return line;
    return "";
  };
  const echo = () => execFileSync("stty", ["echo"], { stdio: "inherit" });
  const interrupted = () => { echo(); process.exit(130); };
  if (tty) { execFileSync("stty", ["-echo"], { stdio: "inherit" }); process.once("SIGINT", interrupted); }
  try {
    const pw = await ask("password: ");
    if (tty) { process.stderr.write("\n"); if ((await ask("again: ")) !== pw) throw new Error("the two passwords differ"); process.stderr.write("\n"); }
    return pw;
  } finally { if (tty) { process.off("SIGINT", interrupted); echo(); } }
}

if (import.meta.main && process.argv.includes("--set-login")) {
  const user = process.argv[process.argv.indexOf("--set-login") + 1] ?? "";
  const gate = operatorGate.check({ requireTty: true });
  if (!gate.ok) {
    console.error(`himmelctl: ui: setting a login is operator-only: ${gate.reasons.join("; ")}`);
    process.exit(1);
  }
  try {
    writeLogin(loginPath(process.env), user, await readPassword());
    console.error(`himmelctl: ui: login set for ${user}`);
    process.exit(0);
  } catch (e) {
    console.error(`himmelctl: ui: ${(e as Error).message}`);
    process.exit(1);
  }
}

if (import.meta.main) {
  const i = process.argv.indexOf("--port");
  const a = process.argv.indexOf("--agui");
  const service = process.argv.includes("--service");
  const aguiWeb = process.env.CONFIG_UI_AGUI_WEB || AGUI_WEB;
  const aguiDist = join(aguiWeb, "dist");
  let fixed: string | undefined;
  if (service) {
    try {
      fixed = readOrCreateToken(tokenPath(process.env), newToken);
      rebuildAguiIfStale((m) => console.error(m), aguiDist, aguiWeb);
    } catch (e) {
      console.error(`himmelctl: ui: ${(e as Error).message}`);
      process.exit(1);
    }
  }
  if (process.argv.includes("--build-if-missing")) buildAguiIfMissing((m) => console.error(m), aguiDist, aguiWeb);
  const { port, token } = startServer({ port: i > 0 ? Number(process.argv[i + 1]) : 0, noIdle: service, token: fixed, tokenFromFile: service, readOnly: process.argv.includes("--read-only"), aguiDist, aguiWeb });
  const run = a > 0 ? process.argv[a + 1] : undefined;
  const agui = a > 0 ? (run && !run.startsWith("--") ? run : "fleet") : undefined;
  const url = launchUrl(`http://${LOOPBACK}:${port}`, token, { landing: landingOf(process.env), agui });
  console.log(service ? url.split("#")[0] : url);
  const stale = url.includes("/agui/") ? aguiStaleWarning(aguiDist, aguiWeb) : null;
  if (stale) console.error(stale);
  process.on("SIGINT", () => process.exit(0));
  process.on("SIGTERM", () => process.exit(0));
}
