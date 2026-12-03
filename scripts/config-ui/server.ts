// `himmelctl ui` — config UI server.
// Loopback only (hostname hard-coded), per-launch token on /api/*, Host check,
// feed shelled from `himmelctl report --json` (execFile, no shell) and redacted.
// P4 adds the two-step writes (spec A12-A14b): POST /api/preview runs an
// action's dry-run and binds a single-use preview id; POST /api/run runs only
// that bound argv under the machine-wide write lock, re-probes the row and
// appends one audit line.
import { execFile, execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { basename, dirname, extname, join, resolve, sep } from "node:path";
import { scrubProviderKeys } from "./scrub-provider-keys";
// redact.js is the shared CommonJS redactor (P2); imported, not copied.
import { redact, redactDeep, envValues } from "../himmelctl/lib/redact.js";
import { parseDotEnv } from "../himmelctl/lib/probes.js";
import { resolveSecretsAsync } from "../lib/resolve-secrets.mjs";
import secretsManifest from "../himmelctl/lib/secrets-manifest.json";
import { ActionError, buildTable, loadRegistries, resolveAction, type Resolved } from "./actions";
// @ts-ignore plain browser ES module, no types
import { shellLine } from "./public/render.js";
import { acquireLock, runChild, type Lock } from "./lock";
import { readBank, readLegs, readMode, readMonitoring, readToolHealth } from "./health-sources";
import { readRagEvalRows } from "./rag-eval";
import { readQuota } from "./quota-sources";
import { boardProjects, loadFeed, readProjects, saveFeed, summarize } from "./projects";
import { appendAudit } from "./audit";
import { busRootOf, journalStream, resolveJournal } from "./agui/sse";
import { readFleet } from "./agui/fleet";
import { readRollupWithJob } from "./rollup";
import { readPhaseStats } from "./phase-stats";
import { readCostAsync } from "./cost";
import { fileReader, liveBoards, readMerged, type Live, type Lock, type Span, readShifts, redactShift, shiftsFile, tick as tickShifts, viewOf } from "./shift";
import { readReviewers } from "./reviewers";
import { eligibleFromInventory, readToolInventory } from "./tool-inventory";
import { scanAgentSetup } from "./agent-setup-scan";
import { findDoc, readBoardFile, readSectionsFile, scrub, validName } from "./agui/board";
import { readOrCreateToken } from "./token-file";
import { DRIFT_REFRESH_MS, driftCheck, driftFile, readBoardExtras, readOwed, refreshDrift, type DriftRefresh } from "./board";
import { legSync, readRoadmap } from "./roadmap";
import { ISSUE_LIMIT, jiraMirrorDir, mergedSettings, readGithubIssues, settingsEnv, trackerSetting, trackerSources } from "./tracker-sources";
import { readVm, writeVm } from "./vm-config";
import { optsOf, readReports, writeReports } from "./report-settings";
import { DAY as REPORT_DAY, listReports, readReport, soFar } from "./reports";
import { readGate, writeGate } from "./review-gate";
import { readRoles, saveRoles } from "./api-roles-settings";
import { readGraph, writeGraph } from "./graph-config";
import { readConfLayers } from "./conf-layers";
import { envFileOf, readCap, writeCap } from "./fleet-cap";
import { applyWrite, KEY_RE, parseWrite, projectKeyOf, type WriteResult } from "./jira-write";
import { applyLocalWrite, parseLocalWrite, readLocalItems } from "./local-tracker";
import { accountCreate, secretWrite, setupState, verifyDoctor, type SecretResult } from "./setup";
import { clearedCookie, createAuth, sessionCookie, writeLogin } from "./login";

const LOOPBACK = "127.0.0.1";
const DEFAULT_IDLE_MS = 30 * 60 * 1000;
// Bun cuts any request idle past 10 s. The feed runs in the
// background (FEED_TIMEOUT_MS, the station took 124 s) and a request waits at
// most FEED_WAIT_MS (under 10 s) before answering 202 for the page to poll.
// The routes that really hold a request: /api/run = re-probe + action + re-probe
// (60 + 120 + 60 = 240 s with today's table); /api/preview = one action.
// startServer refuses to start unless IDLE_TIMEOUT_S covers the worst route
// (computed from the live table) plus IDLE_MARGIN_S; Bun's maximum is 255 s.
const FEED_TIMEOUT_MS = 300_000;
const FEED_WAIT_MS = 8_000;
const FEED_CACHE_MS = 30_000;
const LITERALS_TTL_MS = 5_000;
const LITERALS_WAIT_MS = 1_500;
// every credential the manifest names: the wizard's and the station scripts' (the redactor keeps the secret-named ones)
const SECRET_NAMES = [...secretsManifest.secrets, ...secretsManifest.stationSecrets].map((s: { name: string }) => s.name);
const FEED_REFRESH_MS = 10 * 60 * 1000;
// The progress line probe-progress.cjs writes; anything else on the report's stderr is ignored.
const PROBE_LINE = "himmel-probe ";
const PROBE_SOURCE = /^[\w ,.:@-]{1,80}$/;
const MAX_STDERR_LINE = 4096;
export const IDLE_TIMEOUT_S = 255;
const IDLE_MARGIN_S = 10;
const PREVIEW_TTL_MS = 5 * 60 * 1000;
// The Setup page's Verify step holds its request for the whole doctor run: under IDLE_TIMEOUT_S less IDLE_MARGIN_S.
const VERIFY_TIMEOUT_MS = 200_000;
export const REPROBE_BUDGET_MS = 60_000;
const MAX_BODY = 16 * 1024;
const HISTORY_MS = 30_000; // one ticket's changelog read (the drawer's stage history)
// GET /api/agui/<run>: poll the journal for appends every 500 ms;
// end 2 min after a finished run's file stops growing, and after 4 h regardless.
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
  "/roadmap.js": ["roadmap.js", "application/javascript; charset=utf-8"],
  "/workflow.js": ["workflow.js", "application/javascript; charset=utf-8"],
  "/cost.js": ["cost.js", "application/javascript; charset=utf-8"],
  "/shift.js": ["shift.js", "application/javascript; charset=utf-8"],
  "/report.js": ["report.js", "application/javascript; charset=utf-8"],
  "/setup.js": ["setup.js", "application/javascript; charset=utf-8"],
  "/login": ["login.html", "text/html; charset=utf-8"],
  "/login.js": ["login.js", "application/javascript; charset=utf-8"],
  "/app.css": ["app.css", "text/css; charset=utf-8"],
  // the rail and theme the AG-UI pages share (agui-web bundles its own copy at build time).
  "/nav.js": ["nav.js", "application/javascript; charset=utf-8"],
  "/theme.css": ["theme.css", "text/css; charset=utf-8"],
  "/tokens.css": ["tokens.css", "text/css; charset=utf-8"],
};
// GET /agui/: the built AG-UI page, agui-web/dist (bun build, untracked).
// Not token-gated: the page is static and the token rides the URL fragment; /api/agui/<run> stays gated.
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

// dist is untracked, so a page built before the source last changed is served as is, but says so: on the
// launcher's stderr and in a banner the server puts into index.html (the stale bundle cannot know it is stale).
// A start detects and says, and never rebuilds a stale page under the operator's server: only `--service` rebuilds
// (rebuildAguiIfStale), and a foreground `himmelctl ui` builds a page that was never built (buildAguiIfMissing).
const BUILD_STEP = "cd scripts/config-ui/agui-web && bun run build";
function aguiSourceGone(dist: string, web: string): boolean {
  let listed: unknown;
  try { listed = JSON.parse(readFileSync(join(dist, ".agui-sources"), "utf8")); } catch { return false; } // an older build, or no evidence
  return Array.isArray(listed) && listed.some((f) => typeof f === "string" && !existsSync(join(web, "src", f)));
}
function aguiStale(dist: string, web: string): { built: Date; changed: Date } | null {
  let built: Date;
  try { built = statSync(join(dist, "index.html")).mtime; } catch { return null; } // no dist is AGUI_MISSING's case
  // the manifest is read before src is listed, so a deleted src directory still reads as stale.
  const gone = aguiSourceGone(dist, web);
  try {
    const src = readdirSync(join(web, "src"), { recursive: true }).map((f) => join(web, "src", String(f)));
    // the page also bundles the chief's rail and theme from public/.
    const shared = ["nav.js", "theme.css", "tokens.css"].map((f) => join(web, "..", "public", f)).filter((f) => existsSync(f));
    const stats = [join(web, "index.html"), ...src, ...shared].map((f) => statSync(f));
    const newest = (sts: typeof stats) => sts.map((st) => st.mtime).reduce((a, b) => (b > a ? b : a));
    // a deleted or renamed source leaves no newer mtime, so the build lists its sources in
    // dist/.agui-sources and a listed file that is gone is stale; then the newest directory mtime dates the delete.
    if (gone) return { built, changed: newest(stats) > built ? newest(stats) : new Date() };
    const changed = newest(stats.filter((st) => st.isFile())); // a directory's mtime moves on any add, not an edit
    return changed > built ? { built, changed } : null;
  } catch { return gone ? { built, changed: new Date() } : null; } // unreadable source is no evidence unless a built one is gone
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
  return html.replace(/^(\s*<!doctype[^>]*>)?/i, (d) => d + banner); // the doctype stays first, or the page drops to quirks mode
}

// Only a regular file whose real path stays inside dist; anything else (traversal, a symlink out, a directory) is a 404.
function aguiFile(dist: string, path: string, web = AGUI_WEB): Response {
  let root: string;
  try { root = realpathSync(dist); statSync(join(root, "index.html")); }
  catch { return new Response(AGUI_MISSING, { status: 404, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } }); }
  let rel: string;
  try { rel = decodeURIComponent(path.slice("/agui/".length)) || "index.html"; } catch { return new Response("not found", { status: 404 }); }
  let real: string;
  try { real = realpathSync(join(root, rel)); } catch { return new Response("not found", { status: 404 }); }
  const type = AGUI_TYPES[extname(real)];
  if (!real.startsWith(root + sep) || !type) return new Response("not found", { status: 404 });
  // A rebuild can remove the file between realpath and read: that is a 404 too, never a thrown 500.
  try {
    if (statSync(real).isFile()) {
      const body = real === join(root, "index.html") ? staleBanner(readFileSync(real, "utf8"), root, web) : readFileSync(real);
      return new Response(body, { headers: { "content-type": type, "cache-control": "no-store" } });
    }
  } catch { /* gone */ }
  return new Response("not found", { status: 404 });
}

// GET /dev-graph/<file>: the development graph's data, script and style, read-only from docs/guide/dev-graph, the
// files the docs page loads. Not token-gated (static, like /agui/). Only a regular .json/.js/.css file whose real
// path stays inside the directory; anything else (traversal, a symlink out, a directory) is a 404.
const DEV_GRAPH_DIR = join(CHECKOUT, "docs/guide/dev-graph");
const DEV_GRAPH_TYPES: Record<string, string> = {
  ".json": "application/json", ".js": "application/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
};
function devGraphFile(dir: string, path: string): Response {
  const gone = () => new Response("not found", { status: 404 });
  let root: string, rel: string, real: string;
  try {
    root = realpathSync(dir);
    rel = decodeURIComponent(path.slice("/dev-graph/".length));
    real = realpathSync(join(root, rel));
  } catch { return gone(); }
  const type = DEV_GRAPH_TYPES[extname(real)];
  if (!rel || !real.startsWith(root + sep) || !type) return gone();
  try {
    if (statSync(real).isFile()) return new Response(readFileSync(real), { headers: { "content-type": type, "cache-control": "no-store" } });
  } catch { /* gone between realpath and read */ }
  return gone();
}

type Env = Record<string, string | undefined>;
// root, now, actionTimeoutMs and reprobeBudgetMs are test seams on the function
// only; the CLI entry below never sets them.
export type ServerOpts = {
  port?: number; token?: string; hostname?: string; env?: Env; onIdle?: () => void;
  root?: string; projectRoot?: string; projects?: string[]; /* the Board's Jira projects (--project KEY, repeatable); none = every mirrored project */ now?: () => number; actionTimeoutMs?: number; reprobeBudgetMs?: number; feedWaitMs?: number; feedTimeoutMs?: number; verifyTimeoutMs?: number;
  backgroundFeed?: boolean; feedRefreshMs?: number; noIdle?: boolean;
  readOnly?: boolean; /* himmelctl ui --read-only: set once at start, every non-GET/HEAD request is refused with 403 before any route runs */
  legsScript?: string; legsTimeoutMs?: number; fleetScript?: string; aguiPollMs?: number; aguiIdleMs?: number; aguiMaxMs?: number; aguiDist?: string; aguiWeb?: string;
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

// the pre-keyring login file, next to the service-mode token: read once as a fallback and moved into the keyring.
export const loginPath = (env: Env) => join(env.HOME || homedir(), ".himmel", "state", "ui-login");

// Operator override CONFIG_UI_HIMMELCTL: replaces the himmelctl
// entry the server shells for the feed, the re-probe and every himmelctl action.
// Deliberately read from the production env, not gated: ci.yml and the
// subprocess tests (ui-verb, idle) launch the real server and can only pass env.
function himmelctlBin(env: Env): string {
  return env.CONFIG_UI_HIMMELCTL ?? resolve(import.meta.dir, "../himmelctl/bin.js");
}

// the Jira CLI the Kanban writes shell to, by absolute path. CONFIG_UI_JIRA_CLI replaces it (the tests' stub);
// a worktree has no untracked dist/, so a checkout without one falls back to HIMMEL_REPO, then to the primary of a
// checkout under .claude/worktrees/.
export function jiraBin(env: Env, checkout: string = CHECKOUT): string {
  if (env.CONFIG_UI_JIRA_CLI) return env.CONFIG_UI_JIRA_CLI;
  const rel = "scripts/jira/dist/index.js";
  const own = join(checkout, rel);
  const i = checkout.indexOf(`${sep}.claude${sep}worktrees${sep}`);
  const fallbacks = [env.HIMMEL_REPO ? join(env.HIMMEL_REPO, rel) : "", i < 0 ? "" : join(checkout.slice(0, i), rel)];
  return [own, ...fallbacks].find((p) => p && existsSync(p)) ?? own;
}

// The station anchor the feed judges (config-feed.js repoRoot): the primary checkout behind a worktree
// (git-common-dir), else the checkout itself.
export function stationRoot(checkout: string): string {
  const common = gitCommonDir(checkout);
  return common && basename(common) === ".git" ? dirname(common) : checkout;
}
// the checkout's absolute git-common-dir (shared by every worktree), "" outside git.
function gitCommonDir(checkout: string): string {
  try {
    return execFileSync("git", ["-C", checkout, "rev-parse", "--path-format=absolute", "--git-common-dir"], { encoding: "utf8", timeout: 5000, stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch { return ""; }
}

export type Progress = { i: number; n: number; source: string };
// one `himmel-probe {"i","n","source"}` line, validated; null for anything else.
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

// the report runs under probe-progress.cjs, whose stderr steps reach onProgress.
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
      buf = lines.pop()!.slice(-MAX_STDERR_LINE); // a runaway line without a newline cannot grow the buffer
      for (const l of lines) { const p = parseProbeLine(l.replace(/\r$/, "")); if (p) onProgress(p); }
    });
  });
}

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

export function startServer(opts: ServerOpts = {}): { server: import("bun").Server; port: number; token: string; stop: () => void } {
  if (opts.hostname !== undefined && opts.hostname !== LOOPBACK) throw new Error(`config-ui binds ${LOOPBACK} only (got ${opts.hostname})`);
  const env = opts.env ?? process.env;
  const readOnly = !!opts.readOnly; // a route that declares its own `opts` still sees the start option
  scrubProviderKeys(env);
  const token = opts.token ?? newToken();
  const idleMs = Number(env.CONFIG_UI_IDLE_MS) > 0 ? Number(env.CONFIG_UI_IDLE_MS) : DEFAULT_IDLE_MS;
  const now = opts.now ?? Date.now;
  const root = opts.root ?? CHECKOUT;
  // the project whose .env holds the project-scoped secrets; the directory the server was started in by default.
  const projectRoot = opts.projectRoot ?? process.cwd();
  // the tracker (its git config, its default-bucket store) is the project's, never the checkout the UI is served from
  const trackerRoot = opts.projectRoot ?? opts.root ?? process.cwd();
  // env with the tracker and Jira-mirror settings read from the project's .env (its anchor: the repo top behind a subdirectory or a
  // worktree, never the himmel checkout the UI is served from) and himmel.conf too, per call so an edit shows at once
  const senv = () => settingsEnv(stationRoot(trackerRoot), env);
  const setupOpts = { env, home: env.HOME || homedir(), himmelRoot: root, projectRoot };
  const himmelctl = himmelctlBin(env);
  const stateDir = join(env.HOME || homedir(), ".himmel", "state", "config-ui");
  const lockPath = join(stateDir, "write.lock");
  const auditPath = join(stateDir, "actions.jsonl");
  const auth = createAuth(loginPath(env), now, env);
  const accountOpts = { loginPath: loginPath(env), serviceMode: !!opts.noIdle, env };
  const reprobeMs = opts.reprobeBudgetMs ?? REPROBE_BUDGET_MS;
  // Operator override HIMMEL_REPORT_CADENCE_ROOT (shared with
  // `report`, so the feed and the actions agree): the tree the cadence scripts
  // run from, the checkout by default. Read from the production env, not gated:
  // the action tests and ci.yml rely on it (a stub tree).
  const table = buildTable({ root, cadenceRoot: env.HIMMEL_REPORT_CADENCE_ROOT ?? root, himmelctl, ...loadRegistries(root) });
  const previews = new Map<string, Preview>();
  const publicRoot = join(import.meta.dir, "public");
  let actionWorst = 0;
  for (const [, spec] of table) actionWorst = Math.max(actionWorst, opts.actionTimeoutMs ?? spec.timeoutMs);
  const worstRouteMs = Math.max(2 * reprobeMs + actionWorst, DRIFT_REFRESH_MS);
  if (IDLE_TIMEOUT_S * 1000 < worstRouteMs + IDLE_MARGIN_S * 1000) {
    throw new Error(`config-ui: idleTimeout ${IDLE_TIMEOUT_S}s does not cover the worst route budget ${worstRouteMs}ms plus ${IDLE_MARGIN_S}s`);
  }

  // The redaction literals: the secrets resolver's values for the manifest's names (environment, credentials directory,
  // keyring), the checkout's .env values as the last fallback, and the server env's secret values. Never logged, never on argv.
  // The list only grows: a locked keyring, a timeout or a partial read adds nothing and drops nothing; a value no read saw cannot be masked.
  const seen = new Set<string>();
  let literalsAt = -Infinity, literalsMemo: string[] = [], literalsEpoch = 0, literalsDirty = false;
  let storing = 0;
  let literalsRun: { done: Promise<void>; slow: boolean; epoch: number } | null = null;
  // These two match the secret-name pattern but hold a mode ("off") and a directory, not a credential. Any other name stays.
  const NOT_SECRET_ENV = new Set(["HIMMEL_SECRETS_KEYRING", "HIMMEL_SECRETS_RUNTIME_DIR"]);
  const envForLiterals = () => Object.fromEntries(Object.entries(env).filter(([k]) => !NOT_SECRET_ENV.has(k)));
  const absorb = (values: string[]): void => {
    for (const v of values) {
      seen.add(v);
      seen.add(JSON.stringify(v).slice(1, -1)); // the form it takes inside a JSON string or key: a quote, a backslash, a control character escaped
    }
    literalsMemo = [...seen];
  };
  const readLiterals = async (): Promise<void> => {
    const epoch = literalsEpoch;
    let raw = "";
    try { raw = readFileSync(join(root, ".env"), "utf8"); } catch { /* no .env */ }
    absorb(envValues(raw, parseDotEnv, envForLiterals()));
    absorb(envValues("", parseDotEnv, await resolveSecretsAsync(root, SECRET_NAMES, env)));
    if (epoch === literalsEpoch) { literalsAt = now(); literalsDirty = false; }
  };
  const startLiteralsRead = (): { done: Promise<void>; slow: boolean; epoch: number } => {
    if (literalsRun && literalsRun.epoch === literalsEpoch) return literalsRun;
    const run = { slow: false, epoch: literalsEpoch, done: readLiterals().catch(() => {}).finally(() => { if (literalsRun === run) literalsRun = null; }) };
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
  const readLiteralsNow = async (): Promise<void> => { literalsRun = null; literalsAt = -Infinity; await freshLiterals(); };
  const secretLiterals = (): string[] => {
    if (now() - literalsAt >= LITERALS_TTL_MS) void startLiteralsRead();
    return literalsMemo;
  };
  // Every child output passes the same redactor as the feed, with those literals.
  const redactOut = <T>(v: T): T => redactDeep(v, { literals: secretLiterals() });
  // The child's process group is recorded in the lock, so the lock outlives a server crash while it runs.
  // `config set` writes .env and lanes.local.json under himmelctl's repo root; the feed and the live hooks read the
  // station anchor, so a worktree-served chief points the config children there (an operator override wins).
  const stationEnv = env.HIMMELCTL_REPO_ROOT ? env : { ...env, HIMMELCTL_REPO_ROOT: stationRoot(root) };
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
    const lock = acquireLock(lockPath);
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
    const lock = acquireLock(lockPath);
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    previews.delete(id); // single-use from here on
    let before, r, after, failed = false, counted = false;
    try {
      before = await reprobe(p.rowIds);
      onStart(); // the station is about to change; a request rejected earlier leaves the feed alone
      storing++; counted = true;
      r = await runChild(p.argv, childOpts(p, lock));
      after = await reprobe(p.rowIds);
    } catch { failed = true; } finally { if (counted) storing--; lock.release(); }
    // The action has already run (or was started): a failed append must not hide that behind a 500.
    let audit = "ok";
    try { appendAudit(auditPath, { time: new Date(now()).toISOString(), action: p.action, target: p.target, value: p.value, argv: p.argv, rc: r?.rc ?? null, before: healthOf(before?.probe ?? null), after: healthOf(after?.probe ?? null), ...(failed ? { outcome: "error" as const } : {}) }); }
    catch { audit = "failed"; }
    if (failed || !r || !before || !after) { invalidateLiterals(); return json({ error: "internal error", audit }, 500); }
    const reprobeState = before.state !== "ok" ? before.state : after.state;
    invalidateLiterals();
    await freshLiterals();
    return json(redactOut({ rc: r.rc, timedOut: r.timedOut, command: shellLine(p.argv), output: r.stdout + r.stderr, before: before.probe, after: after.probe, reprobe: reprobeState, audit }));
  }

  // a Kanban drop or Sector select on a local tracker card, written through the tracker seam under the same lock and audit.
  async function localWriteRoute(b: Record<string, unknown>): Promise<Response> {
    const req = parseLocalWrite(b);
    if ("error" in req) return json({ error: req.error }, 400);
    if (!(await trackerSources(senv(), trackerRoot)).includes("local")) return json({ error: "the local tracker is not this project's tracker" }, 403);
    const lock = acquireLock(lockPath);
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    let res: WriteResult | undefined;
    try { res = await applyLocalWrite(req, { env, root: trackerRoot, onSpawn: lock.setGroup }); } catch { /* audited below as an error */ } finally { lock.release(); }
    let audit = "ok";
    try {
      appendAudit(auditPath, { time: new Date(now()).toISOString(), action: req.action, target: req.key, value: req.value, argv: res?.argv ?? [], rc: res?.rc ?? null,
        before: res?.before ?? null, after: res?.after ?? null, ...(!res || res.outcome ? { outcome: "error" as const } : {}) });
    } catch { audit = "failed"; }
    if (!res) return json({ error: "internal error", audit }, 500);
    return json(redactOut({ ...res.body, audit }), res.status);
  }

  // a Kanban drop or Sector select, written to Jira by the CLI under the same write lock and audit as an action.
  async function roadmapWriteRoute(b: Record<string, unknown>): Promise<Response> {
    if (b.backend === "local") return localWriteRoute(b);
    if ("backend" in b && b.backend !== "jira") return json({ error: "backend must be jira or local" }, 400);
    const req = parseWrite(b);
    if ("error" in req) return json({ error: req.error }, 400);
    // GitHub cards are read-only in the page; the server holds the same contract, before the write lock is taken.
    const wenv = senv();
    const first = (await trackerSources(wenv, trackerRoot))[0], setting = trackerSetting(wenv, trackerRoot);
    if (first === "github") return json({ error: "GitHub roadmap is read-only" }, 403);
    // a Jira write needs a Jira project: a local or none project, or any other non-empty setting (a typo, TRACKER=Local, github
    // with gh logged out), never writes Jira, whatever mirror is lying around
    if (first === "local" || first === "none" || (setting !== "" && setting !== "jira")) return json({ error: "this project's tracker is not Jira" }, 403);
    // the card's own project: its key must be one the Board enumerates, and the CLI runs as that project (never a default)
    const onBoard = boardProjects(wenv, opts.projects);
    const project = onBoard.find((p) => p.key === projectKeyOf(req.key, onBoard.map((x) => x.key)));
    if (!project) return json({ error: "the key's project is not on the Board" }, 400);
    const lock = acquireLock(lockPath);
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    const mirrorDir = project.dir; // the mirror the cards read: a drop refreshes that one
    const childEnv = { ...wenv, JIRA_PROJECT_KEY: project.key };
    let res: WriteResult | undefined;
    try {
      res = await applyWrite(req, { bin: jiraBin(env), mirrorDir,
        run: (argv, timeoutMs) => runChild(argv, { cwd: root, env: childEnv, timeoutMs, onSpawn: lock.setGroup }) });
    } catch { /* audited below as an error */ } finally { lock.release(); }
    let audit = "ok";
    try {
      appendAudit(auditPath, { time: new Date(now()).toISOString(), action: req.action, target: req.key, value: req.value, argv: res?.argv ?? [], rc: res?.rc ?? null,
        before: res?.before ?? null, after: res?.after ?? null, ...(!res || res.outcome ? { outcome: "error" as const } : {}) });
    } catch { audit = "failed"; }
    if (!res) return json({ error: "internal error", audit }, 500);
    return json(redactOut({ ...res.body, audit }), res.status);
  }

  // the Board drawer's stage history: the status moves of one ticket, read by the Jira CLI (`history <KEY> --json`, argv, no shell) as the key's own
  // project. Read-only: no lock and no audit row. A failed read is a 502, never an empty list: the drawer says "unavailable" for that.
  async function roadmapHistoryRoute(url: URL): Promise<Response> {
    const keys = url.searchParams.getAll("key");
    const key = keys.length === 1 ? keys[0] : "";
    if (!KEY_RE.test(key)) return json({ error: "key must match <PROJECT>-<n>" }, 400);
    const henv = senv();
    const first = (await trackerSources(henv, trackerRoot))[0], setting = trackerSetting(henv, trackerRoot);
    if (first === "github" || first === "local" || first === "none" || (setting !== "" && setting !== "jira")) return json({ error: "this project's tracker is not Jira" }, 403);
    const onBoard = boardProjects(henv, opts.projects);
    const project = onBoard.find((p) => p.key === projectKeyOf(key, onBoard.map((x) => x.key)));
    if (!project) return json({ error: "the key's project is not on the Board" }, 400);
    const unavailable = () => json({ error: "history unavailable" }, 502);
    let r;
    try { r = await runChild(["node", jiraBin(env), "history", key, "--json"], { cwd: root, env: { ...henv, JIRA_PROJECT_KEY: project.key }, timeoutMs: HISTORY_MS }); } catch { return unavailable(); }
    if (r.rc !== 0) return unavailable();
    let entries: unknown;
    try { entries = JSON.parse(r.stdout); } catch { return unavailable(); }
    const isEntry = (e: unknown) => !!e && typeof e === "object" && typeof (e as { created?: unknown }).created === "string" && Array.isArray((e as { items?: unknown }).items)
      && (e as { items: unknown[] }).items.every((i) => !!i && typeof i === "object"); // a changelog entry: when and what changed; anything else is not the read it claims to be
    if (!Array.isArray(entries) || !entries.every(isEntry)) return unavailable();
    // himmel: the move came from the account himmel signs in to Jira with. The address is compared here and never answered; a person on a shared login reads the same.
    const me = String(mergedSettings(stationRoot(trackerRoot), env).JIRA_EMAIL ?? "").trim().toLowerCase();
    const events = entries.flatMap((e: { created?: unknown; author?: { displayName?: unknown; emailAddress?: unknown }; items?: unknown }) => (Array.isArray(e?.items) ? e.items : [])
      .filter((i: { field?: unknown }) => typeof i?.field === "string" && i.field.toLowerCase() === "status")
      .map((i: { fromString?: unknown; toString?: unknown }) => ({ at: String(e.created ?? ""), who: String(e.author?.displayName ?? "?"), from: i.fromString == null ? "" : String(i.fromString), to: i.toString == null ? "" : String(i.toString), ...(me && String(e.author?.emailAddress ?? "").trim().toLowerCase() === me ? { himmel: true } : {}) })));
    return json(redactOut({ key, events }));
  }

  const boardNotJira = async (benv: Env) => {
    const first = (await trackerSources(benv, trackerRoot))[0];
    return first === "none" || first === "local" || first === "github" || (!first && trackerSetting(benv, trackerRoot) === "local");
  };

  // Tidy up's Refresh: the report-only drift check, its run saved over the old one when it ends clean (board.ts). No lock: nothing here
  // races a write to Jira, and the rename is atomic. A second click, or a second tab, while a run is in flight shares it.
  let driftRefreshing: Promise<DriftRefresh> | null = null;
  async function driftRefreshRoute(): Promise<Response> {
    const benv = senv();
    if (await boardNotJira(benv)) return json({ error: "the active tracker is not Jira" }, 403);
    driftRefreshing ??= (async () => {
      // the drift file's settings as GET /api/board finds them, and the project's mirror and key; no other .env value reaches the child
      const merged = mergedSettings(root, env);
      const pick = (from: Env, keys: string[]) => Object.fromEntries(keys.filter((k) => from[k]).map((k) => [k, from[k]]));
      const run = { ...env, ...pick(merged, ["HIMMEL_FOCUS_DRIFT", "TRACKER_HANDOVERS_DIR", "HANDOVER_DIR"]), ...pick(benv, ["HIMMEL_JIRA_MIRROR", "JIRA_PROJECT_KEY"]) };
      const r = await refreshDrift(run, stationRoot(trackerRoot));
      try {
        appendAudit(auditPath, { time: new Date(now()).toISOString(), action: "board.drift-refresh", target: driftFile(run) ?? "", value: null, argv: ["bash", driftCheck(run)], rc: r.state === "ok" ? 0 : 1, before: null, after: null, ...(r.state === "ok" ? {} : { outcome: "error" as const }) });
      } catch { /* the answer below still carries the outcome */ }
      return r;
    })().finally(() => { driftRefreshing = null; });
    return driftRefreshing.then((body) => json(redactOut(body)), () => json({ state: "failed", reason: "internal error" }, 500));
  }

  // The Verify step: the station's doctor, read-only. A second click while a run is in flight shares it.
  let verifying: Promise<Record<string, unknown>> | null = null;
  function verifyRoute(): Promise<Response> {
    verifying ??= verifyDoctor({ env, doctor: env.HIMMEL_REPORT_DOCTOR || join(stationRoot(root), "scripts", "himmel-doctor.sh"), cwd: root, timeoutMs: opts.verifyTimeoutMs ?? VERIFY_TIMEOUT_MS, redact: redactOut })
      .finally(() => { verifying = null; });
    return verifying.then((body) => json(body), () => json({ state: "error", error: "internal error" }, 500));
  }

  // The value (a secret, or the Account step's password) is in `b` only until the write returns: the audit line and the
  // answer carry the name and the outcome.
  function setupWriteRoute(write: () => SecretResult): Response {
    const lock = acquireLock(lockPath);
    if ("busy" in lock) return json({ error: lock.busy }, 409);
    let r;
    try { r = write(); } finally { lock.release(); }
    if (r.audit) {
      try {
        appendAudit(auditPath, { time: new Date(now()).toISOString(), action: r.audit.action, target: r.audit.target, value: null, argv: [], rc: r.audit.ok ? 0 : 1,
          before: null, after: null, ...(r.audit.ok ? {} : { outcome: "error" as const }) });
      } catch { /* the answer below still carries the outcome */ }
    }
    if (r.status === 200) { feedRun = null; feedLast = null; feedEpoch++; invalidateLiterals(); }
    return json(r.body, r.status);
  }

  // POST /api/login {user, password} and POST /api/logout: same-origin JSON only, the password never answered or audited.
  async function loginRoute(req: Request, path: string, origin: string): Promise<Response> {
    if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
    if (req.headers.get("origin") !== origin) return new Response("bad origin", { status: 403 });
    if ((req.headers.get("content-type") || "").split(";")[0].trim().toLowerCase() !== "application/json") return new Response("json only", { status: 415 });
    if (path === "/api/logout") {
      auth.logout(req.headers.get("cookie"));
      const r = json({ ok: true });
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
  // the idle window never shuts the server down mid-request; the
  // timer re-arms once the last in-flight request ends.
  let active = 0, deferred = false;
  const bump = () => {
    if (opts.noIdle) return; // service mode: the server stays up until it is stopped
    clearTimeout(idle);
    idle = setTimeout(() => {
      if (active > 0) { deferred = true; return; }
      (opts.onIdle ?? (() => process.exit(0)))();
    }, idleMs);
  };

  // The registered projects (re-read per use, so a new registration shows) and the one this UI runs in.
  const here = stationRoot(projectRoot);
  const projectsNow = () => readProjects(env, here);
  // The feed: ONE background report shared by every request, cached briefly.
  // A failure is terminal for that run and never cached, so the next request retries.
  // feedLast is the newest good report, answered at once even while a newer one runs
  // (stale-while-revalidate). An action clears it and bumps feedEpoch: a run started before that never becomes it.
  type FeedRun = {
    startedAt: number; done: boolean; body?: string; error?: string; at: number; promise: Promise<void>;
    epoch: number; progress: Progress | null; waiters: (() => void)[];
  };
  let feedRun: FeedRun | null = null;
  let feedLast: { body: string; at: number } | null = null;
  let feedEpoch = 0;
  const wake = (run: FeedRun) => { for (const w of run.waiters.splice(0)) w(); };
  // The run in flight, else a new one; null when the cached report is fresh (force skips that check).
  function feedStart(force = false): FeedRun | null {
    if (feedRun && !feedRun.done) return feedRun;
    if (!force && feedLast && now() - feedLast.at < FEED_CACHE_MS) return null;
    const run: FeedRun = { startedAt: now(), done: false, at: 0, promise: Promise.resolve(), epoch: feedEpoch, progress: null, waiters: [] };
    active++; // a running report keeps the idle timer from shutting the server down
    const onProgress = (p: Progress) => { if (!run.progress || p.i > run.progress.i) { run.progress = p; wake(run); } };
    run.promise = runFeed(env, opts.feedTimeoutMs ?? FEED_TIMEOUT_MS, onProgress, redactOut) // masked before it is cached or saved
      .then((b) => { run.body = b; if (run.epoch === feedEpoch) { feedLast = { body: b, at: now() }; if (!opts.readOnly) saveFeed(env, projectsNow().current, b); } }, () => { run.error = "himmelctl report --json failed or timed out"; })
      .finally(() => { run.done = true; run.at = now(); wake(run); active--; if (deferred && active === 0) { deferred = false; bump(); } });
    return feedRun = run;
  }
  // Masked again on every read: a cached or saved body may predate a secret the list has learned since.
  const maskFeed = (body: string): string => {
    const literals = secretLiterals();
    try { return JSON.stringify(redactDeep(JSON.parse(body), { literals })); } catch { return String(redactDeep(body, { literals })); }
  };
  const feedBody = (body: string) => new Response(maskFeed(body), { headers: { "content-type": "application/json", "cache-control": "no-store" } });
  const maskLiterals = (body: string, stream = false): string => {
    const o = { literals: secretLiterals(), idKey: true };
    const deep = (v: unknown): unknown => typeof v === "string" ? redact(v, o) : Array.isArray(v) ? v.map(deep) : v && typeof v === "object" ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, deep(x)])) : v;
    const one = (s: string): string => { try { return JSON.stringify(deep(JSON.parse(s))); } catch { return redact(s, o); } };
    return stream && /^(data: |: )/.test(body) ? body.split("\n").map((l) => l.startsWith("data: ") ? `data: ${one(l.slice(6))}` : l).join("\n") : one(body);
  };
  const maskAgain = async (res: Response, epoch: number): Promise<Response> => {
    if ((epoch === literalsEpoch && storing === 0) || res.body === null || !/^(application\/json|text\/plain)/.test(res.headers.get("content-type") ?? "")) return res;
    let text = await res.text();
    for (let round = 0; round < 3 && (round === 0 || epoch !== literalsEpoch); round++) {
      epoch = literalsEpoch;
      await (storing > 0 ? readLiteralsNow() : freshLiterals());
      text = maskLiterals(text);
    }
    if (epoch !== literalsEpoch) return json({ error: "internal error" }, 500);
    const headers = new Headers(res.headers);
    headers.delete("content-length");
    return new Response(text, { status: res.status, statusText: res.statusText, headers });
  };
  const guardStream = (inner: ReadableStream<Uint8Array>): ReadableStream<Uint8Array> => {
    const openedAt = literalsDirty ? -1 : literalsEpoch;
    const reader = inner.getReader();
    const dec = new TextDecoder(), enc = new TextEncoder();
    return new ReadableStream<Uint8Array>({
      async pull(c) {
        const next = await reader.read();
        if (next.done) return c.close();
        let chunk = next.value;
        if (openedAt !== literalsEpoch || storing > 0) {
          await (storing > 0 ? readLiteralsNow() : freshLiterals());
          chunk = enc.encode(maskLiterals(dec.decode(chunk), true));
        }
        c.enqueue(chunk);
      },
      cancel: (why) => reader.cancel(why),
    });
  };
  async function feedRoute(): Promise<Response> {
    const last = feedLast;
    const run = feedStart(); // an expired cache starts a refresh here
    if (last) return feedBody(last.body);
    if (!run) return json({ state: "error", reason: "no report" }, 502); // unreachable: no cached report always starts a run
    // answer as soon as the report lands, the step changes, or the wait runs out.
    let t: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([run.promise, new Promise<void>((r) => { run.waiters.push(r); }), new Promise((r) => { t = setTimeout(r, opts.feedWaitMs ?? FEED_WAIT_MS); })]);
    clearTimeout(t);
    if (!run.done) return json({ state: "running", startedAt: run.startedAt, elapsedMs: now() - run.startedAt, progress: run.progress }, 202);
    if (run.body !== undefined) return feedBody(run.body);
    return json({ state: "error", reason: run.error }, 502);
  }
  // background loading (backgroundFeed): refresh on each tick while the chief is in use.
  let lastSeen = -Infinity;
  const refreshMs = opts.feedRefreshMs ?? FEED_REFRESH_MS;
  const refresher = opts.backgroundFeed ? setInterval(() => { if (now() - lastSeen < refreshMs) feedStart(true); }, refreshMs) : undefined;
  // The Fleet board route and the Shift page serve the chief's board file (board.mjs writes it on every render) and nothing else: a chief with none is reported missing, never built here.
  const shiftBoards = (handover: string) =>
    async (locks: Lock[], spans: Span[]): Promise<Live> => ({ ...(await liveBoards(handover, locks, spans, fileReader)), from: "file" });
  let fleetRun: ReturnType<typeof readFleet> | null = null;
  // The page polls every 5 s and every navigation asks too: requests that arrive during a read share it (never a cached body).
  const warmSecretLiterals = (): void => { void freshLiterals(); };
  function fleetOnce(): ReturnType<typeof readFleet> {
    if (fleetRun) return fleetRun;
    fleetRun = readFleet({
      script: opts.fleetScript ?? join(CHECKOUT, "scripts/config-ui/fleet.sh"), env, home: env.HOME || homedir(), now: now(),
      redact: (v) => String(redactOut(v)),
    }).finally(() => { fleetRun = null; });
    warmSecretLiterals();
    return fleetRun;
  }
  async function route(req: Request): Promise<Response> {
    const origin = `http://${LOOPBACK}:${server.port}`;
    if (req.headers.get("host") !== `${LOOPBACK}:${server.port}`) return new Response("bad host", { status: 403 });
    // read-only mode: the one gate, ahead of every route, so a route added later is refused too
    if (opts.readOnly && req.method !== "GET" && req.method !== "HEAD") return new Response("read-only: this config UI was started with --read-only and refuses every write", { status: 403 });
    const path = new URL(req.url).pathname;
    if (path === "/api/login" || path === "/api/logout") return loginRoute(req, path, origin);
    if (path === "/api/fleet-token") {
      if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
      if (auth.session(req.headers.get("cookie")) === null) return new Response("unauthorized", { status: 401 });
      const from = req.headers.get("origin");
      if (from !== null && from !== origin) return new Response("bad origin", { status: 403 });
      bump();
      return new Response(JSON.stringify({ token }), { headers: { "content-type": "application/json", "cache-control": "no-store", "referrer-policy": "no-referrer" } });
    }
    if (path.startsWith("/api/")) {
      // the launch token (automation, the printed URL) or a login session (the Setup page's secret writes in service mode)
      const session = auth.session(req.headers.get("cookie")) !== null;
      if (!session && !sameToken(req.headers.get("x-himmel-token"), token)) return new Response("unauthorized", { status: 401 });
      bump(); // only an authenticated request keeps the server alive
      await freshLiterals();
      if (req.method === "GET" && path === "/api/mode") return new Response(JSON.stringify({ readOnly: !!opts.readOnly }), { headers: { "content-type": "application/json", "cache-control": "no-store", "x-himmel-session": session ? "1" : "0" } }); // the page's banner and disabled write controls; the header says whether this caller holds a login session
      if (req.method === "GET" && path === "/api/projects") { // never runs a doctor: each project's own cached feed, or "not checked"
        const { current, list } = projectsNow();
        return json(redactOut({ current, projects: list.map((p) => summarize(p, p.name === current, loadFeed(env, list, p.name))) })); // a saved feed may predate a secret the list has learned
      }
      const other = req.method === "GET" && path === "/api/feed" ? new URL(req.url).searchParams.get("project") : null;
      if (other && other !== projectsNow().current) { // another project: its cached feed, else not checked (the doctor runs in the project it checks)
        const c = loadFeed(env, projectsNow().list, other);
        return c ? feedBody(c.body) : json({ state: "not-checked", project: other }, 404);
      }
      if (req.method === "GET" && path === "/api/feed") {
        lastSeen = now();
        if (new URL(req.url).searchParams.get("refresh") === "1") { feedRun = null; feedLast = null; feedEpoch++; } // the refresh button waits for a probe it started: never the cached report, never a run already in flight
        return feedRoute();
      }
      if (path === "/api/tool-health") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const scanEnv = env.HIMMEL_REPO ? env : { ...env, HIMMEL_REPO: stationRoot(root) };
        return json(redactOut(readToolHealth(env, new URL(req.url).searchParams, now(), { eligible: eligibleFromInventory(readToolInventory(scanEnv, now())), repoRoot: scanEnv.HIMMEL_REPO })));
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
      // which tools the station has: a read-only scan of keys and file names, cached until ?rescan=1
      if (path === "/api/tool-inventory") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const scanEnv = env.HIMMEL_REPO ? env : { ...env, HIMMEL_REPO: stationRoot(root) };
        return json(redactOut(readToolInventory(scanEnv, now(), new URL(req.url).searchParams.get("rescan") === "1")));
      }
      if (path === "/api/health") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const [bank, workers, monitoring] = await Promise.all([
          Promise.resolve(readBank(env)),
          readLegs(opts.legsScript ?? join(CHECKOUT, "scripts/config-ui/workers.sh"), env, opts.legsTimeoutMs),
          readMonitoring(env),
        ]);
        return json(redactOut({ bank, workers, monitoring, mode: readMode(root, mergedSettings(root, env)) })); // as the CLI: the checkout's .env, himmel.conf, the non-empty process env winning
      }
      // the Claude and Codex bank windows, read from the two cache files bank-preflight reads. Never probes.
      if (path === "/api/bank") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(readQuota(env, now())));
      }
      // the Shift page: the fleet's current shift (or a closed one, ?id=<opened, ISO with offset>). shift.ts is the one writer of
      // shifts.jsonl; this route polls it and never appends itself. PRs come from gh, both bounds, [opened, closed).
      if (path === "/api/shift") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const handover = env.HANDOVER_DIR || "";
        if (!handover) return json({ state: "none", reason: "no handover root is set (HANDOVER_DIR)" });
        const id = new URL(req.url).searchParams.get("id");
        if (id !== null && !/^[0-9T:+\-Z]{10,40}$/.test(id)) return new Response("bad shift id", { status: 400 });
        const file = shiftsFile(env), at = now();
        const memo = new Map<string, ReturnType<typeof readMerged>>(); // one gh read per exact window within this request
        const mergedIn = (a: number, b: number) => { const k = `${a}:${b}`; if (!memo.has(k)) memo.set(k, readMerged(env, root, a, b)); return memo.get(k)!; };
        const rs = readReports(); // the shift numbers saved on Configure; an unreadable config polls with the defaults
        const opts = "report_day" in rs.body ? optsOf(rs.body) : undefined;
        const snap = await tickShifts({ root: handover, file, now: at, opts, readOnly, merged: mergedIn, boards: shiftBoards(handover) });
        const rows = readShifts(file);
        const win = id === null ? null : rows.find((r) => r.id === id);
        const from = win ? Date.parse(win.opened) : snap.state.open?.opened ?? (rows.length ? Date.parse(rows[rows.length - 1].opened) : at - 86_400_000);
        const merged = await mergedIn(from, win ? Date.parse(win.closed) : at + 60_000);
        const live = id === null ? await shiftBoards(handover)(snap.locks, snap.spans) : { boards: [], missing: [], error: [] };
        return json(redactShift(viewOf({ now: at, rows, snap, id, merged, boards: live.boards, boardMissing: live.missing, boardError: live.error, opts, owed: id === null ? readOwed(env) : undefined }), redactOut));
      }
      // the Morning report page: the dated report files under the handover root (the generator writes them, nothing here does),
      // one report parsed to blocks, and the "so far" view of today's closed shifts. The day is a validated date, never a path.
      if (path === "/api/reports") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const handover = env.HANDOVER_DIR || "";
        if (!handover) return json({ days: [], newest: null, ageHours: null, today: "", reason: "no handover root is set (HANDOVER_DIR)" });
        const t = now(), d = new Date(t);
        const rs = readReports(); // report_day utc cuts the day at UTC midnight; local (and an unreadable config) at the station's
        const utc = "report_day" in rs.body && rs.body.report_day === "utc";
        const today = utc ? d.toISOString().slice(0, 10)
          : `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
        return json(redactOut({ ...listReports(handover, t, today), soFar: soFar(shiftsFile(env), today, utc) }));
      }
      if (path === "/api/report") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const day = new URL(req.url).searchParams.get("day") || "";
        if (!REPORT_DAY.test(day)) return new Response("bad day", { status: 400 });
        const handover = env.HANDOVER_DIR || "";
        return json(redactOut(handover ? readReport(handover, day) : { state: "none", day }));
      }
      // the four Reports and shifts settings: the `reports` section of the himmel config, validated and saved through luna-config.js.
      if (path === "/api/report-settings" && req.method === "GET") { const r = readReports(); return json(redactOut(r.body), r.status); }
      // the weekly roll-up as three trend cards, read from the file weekly-rollup.py wrote. Never recomputed here.
      if (path === "/api/rollup") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(redactOut(await readRollupWithJob(env, join(env.HIMMEL_REPORT_CADENCE_ROOT ?? root, "scripts", "eval", "rollup-cadence.sh"))));
      }
      // the Eval tab: per-phase numbers for the last 7 full days, read from the ticket status records and the review-round files.
      if (path === "/api/phase-stats") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const common = gitCommonDir(root);
        return json(redactOut(readPhaseStats(env, common ? join(common, "cr-review-rounds") : "", now())));
      }
      if (path === "/api/cost") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const day = new URL(req.url).searchParams.get("day") || undefined;
        if (day && !/^\d{4}-\d{2}-\d{2}$/.test(day)) return new Response("bad day", { status: 400 });
        return json(redactOut(await readCostAsync(env, day)));
      }
      if (path === "/api/reviewers") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const common = env.CR_LEDGER ? "" : gitCommonDir(root);
        return json(redactOut(await readReviewers(env, { crLedger: common ? join(common, "cr-critic-scores.jsonl") : "", now })));
      }
      // the tracker sources the rail gates the Board on.
      if (path === "/api/sources") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json({ sources: await trackerSources(senv(), trackerRoot) });
      }
      // the roadmap, read live from the Jira mirror, the plan dir, the drift log and the workers on every request, or from the
      // GitHub issues or the local tracker store when that is the first source. Read-only: the sync list is a plan the chief kit
      // executes, never run here.
      if (path === "/api/roadmap") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const renv = senv();
        const mirrorDir = jiraMirrorDir(renv);
        const first = (await trackerSources(renv, trackerRoot))[0];
        if (first === "none") return json(redactOut({ ...readRoadmap({ mirrorDir, none: true, workers: { state: "absent" } }), sync: [] }));
        if (first === "local" || (!first && trackerSetting(renv, trackerRoot) === "local")) {
          const items = await readLocalItems(env, trackerRoot);
          const r = readRoadmap({ mirrorDir, local: items ?? [], workers: { state: "absent" } });
          return json(redactOut({ ...r, ...(items ? {} : { reason: "the local tracker store could not be read" }), sync: [] }));
        }
        if (first === "github") {
          const issues = await readGithubIssues(env, root);
          const r = readRoadmap({ mirrorDir, github: issues ?? [], workers: { state: "absent" } });
          return json(redactOut({ ...r, ...(issues ? {} : { reason: "gh issue list failed" }), truncated: (issues?.length ?? 0) >= ISSUE_LIMIT, sync: [] }));
        }
        const workers = await readLegs(opts.legsScript ?? join(CHECKOUT, "scripts/config-ui/workers.sh"), env, opts.legsTimeoutMs);
        const driftLog = env.HIMMEL_ROADMAP_DRIFT_LOG || (env.TRACKER_HANDOVERS_DIR ? join(env.TRACKER_HANDOVERS_DIR, "roadmap-drift.tsv") : undefined);
        const nv = new URL(req.url).searchParams.get("nv") === "1"; // the Board's No version tab: those tickets only, read when it opens
        const r = readRoadmap({ mirrorDir, projects: boardProjects(renv, opts.projects), planDir: env.HIMMEL_ROADMAP_PLAN_DIR || undefined, driftLog, workers, noVersion: nv });
        return json(redactOut({ ...r, sync: nv ? [] : legSync(r.tickets) }));
      }
      // the drawer's stage history for one ticket (GET only, read-only; see roadmapHistoryRoute).
      if (path === "/api/roadmap/history") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return roadmapHistoryRoute(new URL(req.url));
      }
      // the Board page's two extra reads: the saved status-drift summary and the chain read. Read-only; each is absent, with the
      // reason, unless its input is found: named in the settings (the checkout's .env, himmel.conf, the non-empty process env
      // winning, as /api/health reads them) or the newest file of that name under the handover root (board.ts).
      if (path === "/api/board") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        // the extras read the Jira mirror: on another active tracker's Board they would show Jira's drift and chains beside its cards
        const benv = senv();
        if (await boardNotJira(benv)) {
          const why = "the active tracker is not Jira";
          return json({ drift: { state: "absent", reason: `no saved drift run: ${why}` }, chains: { state: "absent", reason: `no chain registry: ${why}` } });
        }
        // the handover paths come from the settings as /api/health reads them; the mirror is the project's alone, the one the cards
        // read: the checkout's own mirror and key are dropped, so a project that names none gets the default, as the cards do
        const { HIMMEL_JIRA_MIRROR: _checkoutMirror, JIRA_PROJECT_KEY: _checkoutKey, ...handover } = mergedSettings(root, env);
        const mirror = Object.fromEntries(["HIMMEL_JIRA_MIRROR", "JIRA_PROJECT_KEY"].filter((k) => benv[k]).map((k) => [k, benv[k]]));
        return json(redactOut(await readBoardExtras({ ...handover, ...mirror }, undefined, new URL(req.url).searchParams.get("v") || undefined)));
      }
      // every live session, for the fleet landing at /agui/ with no run. Read-only.
      if (path === "/api/agui/fleet") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(await fleetOnce());
      }
      // the chief board (board.mjs --json, schema himmel.board/1) for the Fleet page, and a worker's doc for its brief link.
      if (path === "/api/agui/board" || path === "/api/agui/brief") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const q = new URL(req.url).searchParams, board = path.endsWith("board");
        const name = q.get(board ? "console" : "worker") ?? (board ? null : q.get("leg")); // legacy ?leg= read: the Fleet page still sends it
        if (!validName(name)) return new Response(board ? "bad console" : "bad worker", { status: 400 });
        const doc = await findDoc(env.HANDOVER_DIR || "", name);
        if (!doc) return new Response("no such doc", { status: 404 });
        if (!board) return new Response(String(scrub(readFileSync(doc, "utf8").slice(0, 200_000), (v) => redactOut(v))), { headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" } });
        // The chief's sections join in the route, not in the shared reader, so the Shift page never gets them (I7); they do not depend on the board file,
        // so the no-board answer carries them too. `sections_error` is set for an oversize or unparseable sidecar.
        const [r, { sections, error: sections_error }] = await Promise.all([readBoardFile(doc), readSectionsFile(doc)]);
        const extra = { sections, ...(sections_error ? { sections_error } : {}) };
        return r ? json(scrub({ ...(r.body as object), ...extra }, (v) => redactOut(v))) : json(scrub({ error: "no board file for this console", ...extra }, (v) => redactOut(v)), 503);
      }
      if (path.startsWith("/api/agui/")) {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        const run = path.slice("/api/agui/".length);
        let found = await resolveJournal(env.HOME || homedir(), run);
        // A miss: the live census registers each session's own config root (as a Fleet poll does), then one retry.
        // The run id is the only request input; no parameter names a root.
        // A read already in flight may predate this session, so a still-missing run gets one fresh read.
        if ("status" in found && found.status === 404) {
          const joined = fleetRun !== null;
          await fleetOnce().catch(() => undefined);
          found = await resolveJournal(env.HOME || homedir(), run);
          if (joined && "status" in found && found.status === 404) { await fleetOnce().catch(() => undefined); found = await resolveJournal(env.HOME || homedir(), run); }
        }
        if ("status" in found) return new Response(found.status === 400 ? "bad run id" : found.status === 404 ? "no such run" : "run id is ambiguous", { status: found.status });
        // Secrets in the transcript pass the same redactor as every other output, with the list as it is now (the stream is long-lived).
        active++; // an open stream keeps the idle timer from shutting the server down
        const body = guardStream(journalStream(found.path, {
          threadId: run, pollMs: opts.aguiPollMs ?? AGUI_POLL_MS, idleMs: opts.aguiIdleMs ?? AGUI_IDLE_MS, maxMs: opts.aguiMaxMs ?? AGUI_MAX_MS,
          redact: (v) => redactOut(v),
          busRoot: busRootOf(env, env.HOME || homedir()),
          onClose: () => { active--; if (deferred && active === 0) { deferred = false; bump(); } },
        }));
        return new Response(body, { headers: { "content-type": "text/event-stream", "cache-control": "no-store" } });
      }
      // which secrets are set (presence only) and the commit rules in effect, for the Setup page.
      if (path === "/api/setup") {
        if (req.method !== "GET") return new Response("method not allowed", { status: 405 });
        return json(await setupState({ ...setupOpts, ...accountOpts }));
      }
      // the vm section of the himmel config, validated and saved through luna-config.js.
      if (path === "/api/vm" && req.method === "GET") { const v = readVm(); return json(redactOut(v.body), v.status); }
      // the review gate: reviewers, order, mode and required, read through the one resolver; a write edits the critics.local.json overlay only.
      if (path === "/api/review-gate" && req.method === "GET") { const g = readGate(env); return json(redactOut(g.body), g.status); }
      // the fleet cap: HIMMEL_FLEET_CAP read as gate policy (config.json .policy, then the station .env); a write is refused.
      if (path === "/api/fleet-cap" && req.method === "GET") { const c = readCap(capEnvFile(), env); return json(redactOut(c.body), c.status); }
      // the API account role map (Multi accounts): the map and one row per account; a write goes through the role map owner's validated writer.
      if (path === "/api/api-roles" && req.method === "GET") { const r = await readRoles(env); return json(redactOut(r.body), r.status); }
      if (path === "/api/graph-choices" && req.method === "GET") { const g = await readGraph(env); return json(redactOut(g.body), g.status); }
      if (path !== "/api/board/drift-refresh" && path !== "/api/preview" && path !== "/api/run" && path !== "/api/vm" && path !== "/api/report-settings" && path !== "/api/review-gate" && path !== "/api/api-roles" && path !== "/api/graph-choices" && path !== "/api/fleet-cap" && path !== "/api/roadmap/write" && path !== "/api/setup/secret" && path !== "/api/setup/account" && path !== "/api/setup/verify") return new Response("not found", { status: 404 });
      if (req.method !== "POST") return new Response("method not allowed", { status: 405 });
      if (req.headers.get("origin") !== origin) return new Response("bad origin", { status: 403 });
      if ((req.headers.get("content-type") || "").split(";")[0].trim().toLowerCase() !== "application/json") return new Response("json only", { status: 415 });
      const text = await req.text();
      if (text.length > MAX_BODY) return json({ error: "body too large" }, 413);
      let b: unknown;
      try { b = JSON.parse(text); } catch { return json({ error: "bad json" }, 400); }
      if (!b || typeof b !== "object" || Array.isArray(b)) return json({ error: "bad json" }, 400);
      if (path === "/api/review-gate") { const g = writeGate(env, b as Record<string, unknown>); return json(redactOut(g.body), g.status); }
      if (path === "/api/api-roles") { const r = await saveRoles(b as Record<string, unknown>, env); return json(redactOut(r.body), r.status); }
      if (path === "/api/graph-choices") { const g = await writeGraph(b as Record<string, unknown>, env); return json(redactOut(g.body), g.status); }
      if (path === "/api/fleet-cap") {
        const lock = acquireLock(lockPath);
        if ("busy" in lock) return json({ error: lock.busy }, 409);
        let c;
        try { c = writeCap(capEnvFile(), env, b as Record<string, unknown>); } finally { lock.release(); }
        if (c.status === 200) { feedRun = null; feedLast = null; feedEpoch++; }
        return json(redactOut(c.body), c.status);
      }
      if (path === "/api/report-settings") { const r = writeReports(b as Record<string, unknown>); return json(redactOut(r.body), r.status); }
      if (path === "/api/vm") { const v = writeVm(b as Record<string, unknown>); return json(redactOut(v.body), v.status); }
      if (path === "/api/roadmap/write") return roadmapWriteRoute(b as Record<string, unknown>);
      if (path === "/api/setup/secret") return setupWriteRoute(() => secretWrite(b as Record<string, unknown>, { ...setupOpts, serviceMode: !!opts.noIdle, session }));
      if (path === "/api/setup/account") return setupWriteRoute(() => accountCreate(b as Record<string, unknown>, accountOpts));
      if (path === "/api/setup/verify") return verifyRoute();
      if (path === "/api/board/drift-refresh") return driftRefreshRoute();
      if (path === "/api/preview") return previewRoute(b as Record<string, unknown>);
      let started = false;
      const res = await runRoute(b as Record<string, unknown>, () => { started = true; });
      // An action ran: the next feed re-probes, never reusing a cached or in-flight (pre-action) report.
      if (started) { feedRun = null; feedLast = null; feedEpoch++; }
      return res;
    }
    if (req.method === "GET" && path === "/agui") return new Response(null, { status: 308, headers: { location: "/agui/" } });
    if (req.method === "GET" && path.startsWith("/agui/")) return aguiFile(opts.aguiDist ?? AGUI_DIST, path, opts.aguiWeb ?? AGUI_WEB);
    if (req.method === "GET" && path.startsWith("/dev-graph/")) return devGraphFile(DEV_GRAPH_DIR, path);
    const file = STATIC[path];
    if (req.method === "GET" && file) return new Response(readFileSync(join(publicRoot, file[0])), { headers: { "content-type": file[1], "cache-control": "no-store" } });
    return new Response("not found", { status: 404 });
  }
  const server = Bun.serve({
    hostname: LOOPBACK, // hard-coded: never configurable
    idleTimeout: IDLE_TIMEOUT_S,
    port: opts.port ?? 0,
    maxRequestBodySize: MAX_BODY, // bounds buffering before req.text(); the length check below stays
    async fetch(req) {
      let res: Response;
      active++;
      const epoch = literalsEpoch;
      try { res = await maskAgain(await route(req), epoch); } catch { res = json({ error: "internal error" }, 500); }
      finally { active--; if (deferred && active === 0) { deferred = false; bump(); } }
      for (const [k, v] of Object.entries(SECURITY_HEADERS)) res.headers.set(k, v);
      return res;
    },
  });
  bump();
  if (opts.backgroundFeed && !opts.noIdle) feedStart(true); // prewarm, so the report is there when the console opens
  return { server, port: server.port, token, stop: () => { clearTimeout(idle); clearInterval(refresher); server.stop(true); } };
}

// `himmelctl ui` prints ONE URL. LANDING is the operator's switch: "fleet" lands on the fleet
// (Config and Health one click away in the rail), "config" on the config page. The fleet is the landing only
// when agui-web/dist is built; else the chief, whose Fleet link answers with the build steps.
export const LANDING: "fleet" | "config" = "fleet";
export function launchUrl(base: string, token: string, o: { landing: "fleet" | "config"; built: boolean; agui?: string }): string {
  if (o.agui && o.agui !== "fleet") return `${base}/agui/#t=${token}&run=${o.agui}`;
  return o.agui === "fleet" || (o.landing === "fleet" && o.built) ? `${base}/agui/#t=${token}` : `${base}/#t=${token}`;
}

// Service mode starts with the page built from the current sources: a missing, old or source-orphaned dist is rebuilt.
export function rebuildAguiIfStale(log: (m: string) => void, dist = AGUI_DIST, web = AGUI_WEB): void {
  if (existsSync(join(dist, "index.html")) && !aguiStale(dist, web)) return;
  log("himmelctl: ui: rebuilding the AG-UI page");
  buildAgui(web);
}

function buildAgui(web: string): void {
  // never keyed on node_modules existing: a start killed mid-install leaves it half-populated, and the build would die on it.
  execFileSync("bun", ["install", "--frozen-lockfile"], { cwd: web, stdio: ["ignore", 2, 2] });
  execFileSync("bun", ["run", "build"], { cwd: web, stdio: ["ignore", 2, 2] });
}

// A foreground `himmelctl ui` (--build-if-missing) builds the page that was never built. dist/.agui-sources is the
// build's last write, so an interrupted build has none and is retried. There is no deadline: the line below shows,
// and Ctrl-C stops it. A failure warns naming the step and returns, so the server starts on the config page.
export function buildAguiIfMissing(log: (m: string) => void, dist = AGUI_DIST, web = AGUI_WEB): void {
  if (existsSync(join(dist, ".agui-sources"))) return;
  const hadPage = existsSync(join(dist, "index.html"));
  log("himmelctl: ui: building the AG-UI page (first use, about a minute)");
  try {
    buildAgui(web);
  } catch (e) {
    log(`himmelctl: ui: building the AG-UI page failed (${(e as Error).message}); the server starts without it. Build it by hand: ${BUILD_STEP}`);
    // an older build, or one another start finished meanwhile, stays; only a half-built page with no marker goes.
    if (!hadPage && !existsSync(join(dist, ".agui-sources"))) {
      try { rmSync(dist, { recursive: true, force: true }); } catch { /* a dist that cannot be removed stays; the server still starts */ }
    }
  }
}

// The password for --set-login: one stdin line, echo off on a terminal and asked twice there.
async function readPassword(): Promise<string> {
  const tty = process.stdin.isTTY;
  const ask = async (prompt: string) => {
    if (tty) process.stderr.write(prompt);
    for await (const line of console) return line;
    return "";
  };
  const echo = () => execFileSync("stty", ["echo"], { stdio: "inherit" });
  const interrupted = () => { echo(); process.exit(130); }; // Ctrl-C at the prompt skips the finally below
  if (tty) { execFileSync("stty", ["-echo"], { stdio: "inherit" }); process.once("SIGINT", interrupted); }
  try {
    const pw = await ask("password: ");
    if (tty) { process.stderr.write("\n"); if ((await ask("again: ")) !== pw) throw new Error("the two passwords differ"); process.stderr.write("\n"); }
    return pw;
  } finally { if (tty) { process.off("SIGINT", interrupted); echo(); } }
}

if (import.meta.main && process.argv.includes("--set-login")) {
  // --set-login <user>: stores the UI login (user + scrypt hash) in the keyring and exits; a running server reads it on the next login.
  const user = process.argv[process.argv.indexOf("--set-login") + 1] ?? "";
  try {
    writeLogin(loginPath(process.env), user, await readPassword());
    console.error(`himmelctl: ui: login set for ${user}`);
    process.exit(0);
  } catch (e) {
    console.error(`himmelctl: ui: ${(e as Error).message}`);
    process.exit(1);
  }
}

// --project KEY (repeatable, or --project=KEY): the Jira projects the Board is narrowed to; none given is every mirrored project.
export const projectFlags = (argv: string[]): string[] =>
  argv.flatMap((x, n, all) => (x === "--project" && all[n + 1] ? [all[n + 1]] : x.startsWith("--project=") ? [x.slice("--project=".length)] : []));

if (import.meta.main) {
  const i = process.argv.indexOf("--port");
  const a = process.argv.indexOf("--agui");
  // --service (himmelctl ui --service, a systemd user unit): a token that outlives the process, no idle exit.
  const service = process.argv.includes("--service");
  let fixed: string | undefined;
  if (service) {
    try {
      fixed = readOrCreateToken(join(process.env.HOME || homedir(), ".himmel", "state", "ui-token"), newToken);
      rebuildAguiIfStale((m) => console.error(m));
    } catch (e) {
      console.error(`himmelctl: ui: ${(e as Error).message}`);
      process.exit(1);
    }
  }
  // himmelctl ui (foreground) passes --build-if-missing; the URL line below is printed after the build, stdout stays the URL alone.
  if (process.argv.includes("--build-if-missing")) buildAguiIfMissing((m) => console.error(m));
  // the operator lands on Fleet (another page); the config report loads meanwhile.
  // --project KEY (repeatable, or --project=KEY): narrow the Board to these Jira projects; with none it covers every mirrored project.
  const only = projectFlags(process.argv);
  const { port, token } = startServer({ port: i > 0 ? Number(process.argv[i + 1]) : 0, backgroundFeed: true, noIdle: service, token: fixed, readOnly: process.argv.includes("--read-only"), ...(only.length ? { projects: only } : {}) });
  // himmelctl ui --agui [<run>]: the launcher has already resolved and validated the run id; with none, the
  // fleet landing.
  const run = a > 0 ? process.argv[a + 1] : undefined;
  const agui = a > 0 ? (run && !run.startsWith("--") ? run : "fleet") : undefined;
  const url = launchUrl(`http://${LOOPBACK}:${port}`, token, { landing: LANDING, built: existsSync(join(AGUI_DIST, "index.html")), agui });
  console.log(url);
  const stale = url.includes("/agui/") ? aguiStaleWarning() : null;
  if (stale) console.error(stale);
  process.on("SIGINT", () => process.exit(0));
  process.on("SIGTERM", () => process.exit(0));
}
