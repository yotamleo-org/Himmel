// health-sources.ts — the read-only sources behind GET /api/health.
import { spawn } from "node:child_process";
import { closeSync, fstatSync, openSync, readFileSync, readSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { readToolHealth as readToolHealthRollup } from "../eval/worker-digest/tool-health.mjs";
import { chainWindow, readChainLogs, readChainLogsAsync } from "../eval/worker-digest/chain-incidents.mjs";
import { rtkHistory } from "./rtk-history";
import { readStationPressure } from "./station-pressure";
type ToolHealthOpts = { rtk?: unknown; eligible?: Record<string, string[]> | null; repoRoot?: string | null; t3?: unknown[] | null };
const rollToolHealth = (env: Env, query: URLSearchParams | undefined, now: number | undefined, { rtk, eligible, t3 }: ToolHealthOpts, chain: unknown) =>
  readToolHealthRollup(env, query, now, { estimateListing: true, rtk: rtk ?? rtkHistory(env), eligible, chain, t3 });
export const readToolHealth = (env: Env = process.env, query?: URLSearchParams, now = Date.now(), opts: ToolHealthOpts = {}) =>
  rollToolHealth(env, query, now, opts, readChainLogs(env, opts.repoRoot ?? null, chainWindow(query, now)));
export const readToolHealthAsync = async (env: Env, query: URLSearchParams, now: number, opts: ToolHealthOpts = {}) =>
  rollToolHealth(env, query, now, opts, await readChainLogsAsync(env, opts.repoRoot ?? null, chainWindow(query, now)));
// @ts-ignore plain ES module, no types
import { projectModeTracker, projectModeForge, projectModeIdRequired } from "../lib/project-mode.mjs";

type Env = Record<string, string | undefined>;
export type Section = { state: "ok" | "absent" | "error"; reason?: string; [k: string]: unknown };

const TAIL_BYTES = 64 * 1024;
const MONITOR_TIMEOUT_MS = 2000;
const WORKERS_TIMEOUT_MS = 5000;

export function readBank(env: Env): Section {
  const file = env.CADENCE_USAGE_LEDGER || join(env.HOME || homedir(), ".himmel", "cadence-ledger.jsonl");
  let text: string;
  try {
    const fd = openSync(file, "r");
    try {
      const size = fstatSync(fd).size, start = Math.max(0, size - TAIL_BYTES);
      const from = Math.max(0, start - 1);
      const buf = Buffer.alloc(size - from);
      readSync(fd, buf, 0, buf.length, from);
      text = buf.toString("utf8");
      if (start > 0) text = text.slice(text.indexOf("\n") + 1);
    } finally { closeSync(fd); }
  } catch { return { state: "absent", reason: "no usage-preflight ledger" }; }
  const lines = text.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    let r: Record<string, unknown>;
    try { r = JSON.parse(lines[i]); } catch { continue; }
    if (!r || typeof r !== "object" || (r.five_hour == null || r.five_hour === "") && (r.seven_day == null || r.seven_day === "")) continue;
    const { ts, verdict, five_hour, seven_day, age, degraded } = r;
    return { state: "ok", row: { ts, verdict, five_hour, seven_day, age, degraded } };
  }
  return { state: "absent", reason: "no usage-preflight ledger row with usage figures" };
}

export const readPressure = (env: Env): Section => readStationPressure(env);

const DESK_OLD_MS = 5 * 60_000;
type Desk = { ts: string; startsPerS: number | null; starts: { name: string }[] | null; pushedOut: { name: string; mb: number; back_ms: number } | null };

const near = (n: number) => Number(n.toPrecision(2));

export function readDesk(env: Env, now: number, pressure: Section = process.platform === "linux" ? readPressure(env) : { state: "absent" }) {
  const desk = pressure.desk as Desk | null | undefined;
  if (!desk || !(now - Date.parse(desk.ts) < DESK_OLD_MS)) return { desk: null };
  const psi = pressure.psi as Record<string, { some?: { avg60: number } } | null>;
  const waited = (kind: string) => (psi[kind]?.some ? Math.round(psi[kind].some.avg60) : null);
  const out = desk.pushedOut;
  const from = [...new Set((desk.starts ?? []).map((s) => s.name))].slice(0, 3);
  return { desk: { processor: waited("cpu"), memory: waited("memory"), startsPerS: desk.startsPerS === null ? null : near(desk.startsPerS), from, pushedOut: out && { name: out.name, mb: near(out.mb), back_ms: near(out.back_ms) } } };
}

export function readMode(cwd: string, env: Env): Section {
  const o = { cwd, env };
  try {
    return { state: "ok", tracker: projectModeTracker(o), forge: projectModeForge({ ...o, quiet: true }), idRequired: projectModeIdRequired(o) };
  } catch (e) {
    return { state: "error", reason: String((e as Error)?.message || e) };
  }
}

export function readLegs(script: string, env: Env, timeoutMs = WORKERS_TIMEOUT_MS): Promise<Section> {
  return new Promise((resolve) => {
    let out = "", done = false;
    const child = spawn("bash", [script], { env: env as NodeJS.ProcessEnv, detached: true, stdio: ["ignore", "pipe", "ignore"] });
    const finish = (s: Section) => { if (!done) { done = true; clearTimeout(timer); resolve(s); } };
    const timer = setTimeout(() => {
      try { process.kill(-child.pid!, "SIGKILL"); } catch { }
      finish({ state: "error", reason: "workers view timed out" });
    }, timeoutMs);
    child.stdout.on("data", (d) => { out += d; });
    child.on("error", () => finish({ state: "error", reason: "workers view failed to start" }));
    child.on("close", (rc) => {
      if (rc === 3) return finish({ state: "absent", reason: "no handover root" });
      if (rc !== 0) return finish({ state: "error", reason: `workers view exited ${rc}` });
      try {
        const j = JSON.parse(out);
        if (!j.manifest) return finish({ state: "absent", reason: "no fleet manifest" });
        finish({ state: "ok", manifest: j.manifest, workers: j.workers });
      } catch { finish({ state: "error", reason: "workers view printed no JSON" }); }
    });
  });
}

const LOOPBACK_HOSTS = new Set(["127.0.0.1", "localhost", "[::1]", "::1"]);
const refused = (e: unknown) => { const c = (e as { code?: string })?.code; return c === "ConnectionRefused" || c === "ECONNREFUSED"; };

async function probe(url: string): Promise<{ res?: Response; section?: Section }> {
  try {
    const res = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(MONITOR_TIMEOUT_MS) });
    if (!res.ok) return { section: { state: "error", reason: `HTTP ${res.status}` } };
    return { res };
  } catch (e) {
    return { section: refused(e) ? { state: "absent", reason: "not running" } : { state: "error", reason: "no answer" } };
  }
}

export async function readMonitoring(env: Env): Promise<Section> {
  const base = env.HIMMEL_PROMETHEUS_URL || "http://127.0.0.1:9090";
  const port = env.HIMMEL_FLOW_EXPORTER_PORT || "9877";
  let promUrl: URL;
  try { promUrl = new URL(base); } catch { return { state: "error", reason: "bad HIMMEL_PROMETHEUS_URL", prometheus: { state: "error" }, exporter: { state: "absent" } }; }
  if (!LOOPBACK_HOSTS.has(promUrl.hostname)) return { state: "error", reason: "non-loopback URL refused", prometheus: { state: "error", reason: "non-loopback URL refused" }, exporter: { state: "absent" } };

  const [p, e] = await Promise.all([
    probe(`${promUrl.origin}/api/v1/alerts`),
    probe(`http://127.0.0.1:${/^\d+$/.test(port) ? port : "9877"}/metrics`),
  ]);
  let prometheus: Section = p.section ?? { state: "ok" };
  if (p.res) {
    try {
      const j = (await p.res.json()) as { status?: string; data?: { alerts?: { state?: string; labels?: Record<string, string>; annotations?: Record<string, string> }[] } };
      if (j.status !== "success" || !Array.isArray(j.data?.alerts)) throw new Error("not a Prometheus alerts answer");
      const alerts = j.data!.alerts!.filter((a) => a.state === "firing")
        .map((a) => ({ alertname: a.labels?.alertname ?? "", severity: a.labels?.severity ?? "", summary: a.annotations?.summary ?? "" }));
      prometheus = { state: "ok", alerts };
    } catch { prometheus = { state: "error", reason: "unreadable alerts" }; }
  }
  const exporter: Section = e.section ?? { state: "ok" };
  const state = prometheus.state === "ok" || exporter.state === "ok" ? "ok" : prometheus.state === "error" || exporter.state === "error" ? "error" : "absent";
  return { state, prometheus, exporter };
}

export type StateFinding = { severity: "CRITICAL" | "WARN"; id: string; reason: string };

export function readStateHealth(repoRoot: string, env: Env, timeoutMs = WORKERS_TIMEOUT_MS): Promise<Section> {
  const registry = env.HIMMEL_STATE_HEALTH_REGISTRY || join(repoRoot, "scripts", "lib", "state-health-registry.tsv");
  const dir = env.HIMMEL_STATE_HEALTH_DIR || join(env.HOME || homedir(), ".himmel", "state", "health");
  let rows: { id: string; class: string }[];
  try {
    rows = readFileSync(registry, "utf8").split("\n").filter((l) => l && !l.startsWith("#")).map((l) => l.split("\t")).map((c) => ({ id: c[0], class: c[1] }));
  } catch { return Promise.resolve({ state: "absent", reason: "no state-health registry" }); }
  return new Promise((resolve) => {
    let out = "", done = false;
    const child = spawn("bash", ["-c", '. "$1" && state_health_eval "$2" "$3"', "_", join(repoRoot, "scripts", "lib", "state-health.sh"), registry, dir],
      { env: env as NodeJS.ProcessEnv, detached: true, stdio: ["ignore", "pipe", "ignore"] });
    const finish = (s: Section) => { if (!done) { done = true; clearTimeout(timer); resolve(s); } };
    const timer = setTimeout(() => {
      try { process.kill(-child.pid!, "SIGKILL"); } catch { }
      finish({ state: "error", reason: "state-health read timed out" });
    }, timeoutMs);
    child.stdout.on("data", (d) => { out += d; });
    child.on("error", () => finish({ state: "error", reason: "state-health read failed to start" }));
    child.on("close", (rc) => {
      if (rc === 2) return finish({ state: "error", reason: "the state-health registry could not be read" });
      if (rc !== 0) return finish({ state: "error", reason: `state-health read exited ${rc}` });
      const findings: StateFinding[] = out.split("\n").flatMap((line) => {
        const m = /^(CRITICAL|WARN) (\S+) (.*)$/.exec(line);
        return m ? [{ severity: m[1] as StateFinding["severity"], id: m[2], reason: m[3] }] : [];
      });
      finish({ state: "ok", rows, findings });
    });
  });
}

const CACHE_HISTORY_POINTS = 48;

export type CacheHistoryPoint = { ts: number; hit_pct: number };

const cacheStateDir = (env: Env) => env.CACHE_HEALTH_STATE_DIR || join(env.HOME || homedir(), ".himmel", "state", "cache-health");

function parseHistoryLine(line: string): CacheHistoryPoint | null {
  try {
    const r = JSON.parse(line);
    if (r && typeof r === "object" && typeof r.ts === "number" && Number.isFinite(r.ts) && typeof r.overall === "number" && Number.isFinite(r.overall)) {
      return { ts: r.ts, hit_pct: r.overall };
    }
  } catch { }
  return null;
}

export function readCacheHistory(env: Env): CacheHistoryPoint[] {
  let text: string;
  try { text = readFileSync(join(cacheStateDir(env), "history.jsonl"), "utf8"); } catch { return []; }
  return text.split("\n").flatMap((l) => { const p = l ? parseHistoryLine(l) : null; return p ? [p] : []; }).slice(-CACHE_HISTORY_POINTS);
}

const finiteNum = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : null);

function parseProbeSummary(out: string, history: CacheHistoryPoint[]): Section {
  try {
    const j = JSON.parse(out);
    if (j && typeof j === "object" && j.fleet && typeof j.fleet === "object" && Array.isArray(j.sessions) && j.sessions.every((s: unknown) => s && typeof s === "object")) {
      const skipped = typeof j.skipped_files === "number" ? j.skipped_files : 0;
      const generated_at = finiteNum(j.generated_at);
      const written_at = finiteNum(j.written_at) ?? generated_at;
      const window = j.window && typeof j.window === "object" ? j.window : null;
      return { state: "ok", generated_at, written_at, window, fleet: j.fleet, sessions: j.sessions, history, skipped_files: skipped };
    }
  } catch { }
  return { state: "error", reason: "prompt-cache summary is unreadable", history };
}

export function readPromptCache(env: Env): Section {
  const history = readCacheHistory(env);
  let text: string;
  try { text = readFileSync(join(cacheStateDir(env), "summary.json"), "utf8"); }
  catch { return { state: "absent", reason: "no prompt-cache summary yet", history }; }
  return parseProbeSummary(text, history);
}
