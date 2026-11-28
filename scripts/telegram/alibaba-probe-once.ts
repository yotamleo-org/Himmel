// scripts/telegram/alibaba-probe-once.ts
// The deferred LIVE touchpoint for the Alibaba
// quota-gauge probe (companion to the PURE quota-gauge-alibaba.ts module shipped
// in PR #950/#951). Invoke-only and PIGGYBACKED on a qwen* dispatch from
// scripts/hermes/invoke.sh: NO always-on surface (no hook, no daemon, no cron,
// no poll loop). The probe runs at most ONCE per invocation and self-throttles.
//
// Flow: read ALIBABA_QUOTA_{AK,SK,PROM_URL} (process.env -> repo .env ->
// main-checkout .env); SKIP SILENTLY (rc 0) when any is missing. A freshness
// marker enforces a MIN 60s gap between probes (stale-skip is rc 0). Query the
// Prometheus instant endpoint (HTTP Basic base64(AK:SK), `query=model_usage`);
// on HTTP 429 record a backoff and skip (no in-line retry); on success feed
// parseModelUsage + resolveGrants + buildAlibabaRows and append every row to the
// quota-gauge ledger. NEVER prints secret values; the credential pair lives only
// in the Authorization header passed to the fetch.
//
// All I/O (fetch, marker read/write, append) is injected into runProbe so the
// core is unit-testable with NO network and NO real fs. The thin main() wires
// the real fetch + fs + appendQuotaGauge and is the only thing that runs live.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  alibabaEnv, alibabaEnvReady, parseModelUsage, resolveGrants, buildAlibabaRows,
} from "./quota-gauge-alibaba";
import { appendQuotaGauge, ledgerPath } from "./quota-gauge";
import { resolveSecrets } from "../lib/resolve-secrets.mjs";
import type { QuotaGaugeRecord } from "./quota-gauge";

export const MIN_PROBE_GAP_S = 60;

export function markerPath(env: Record<string, string | undefined> = process.env): string {
  const override = env.HIMMEL_ALIBABA_PROBE_MARKER;
  if (override && override.trim()) return override;
  return join(dirname(ledgerPath(env)), "alibaba-probe-lastrun");
}

export function shouldProbe(lastProbeMs: number | null, nowMs: number, gapS: number = MIN_PROBE_GAP_S): boolean {
  if (lastProbeMs === null) return true;
  return nowMs - lastProbeMs >= gapS * 1000;
}

export function basicAuthHeader(accessKey: string, accessSecret: string): string {
  return "Basic " + Buffer.from(`${accessKey}:${accessSecret}`).toString("base64");
}

export function buildPromQueryUrl(promUrl: string): string {
  const trimmed = promUrl.trim();
  const qIdx = trimmed.indexOf("?");
  let path = (qIdx === -1 ? trimmed : trimmed.slice(0, qIdx)).replace(/\/+$/, "");
  const params = qIdx === -1 ? "" : trimmed.slice(qIdx + 1);
  if (!/\/api\/v1\/query$/.test(path)) path = `${path}/api/v1/query`;
  return params ? `${path}?${params}&query=model_usage` : `${path}?query=model_usage`;
}

export type FetchResult =
  | { status: "ok"; body: unknown }
  | { status: "rate_limited" }
  | { status: "error"; message: string };

export type ProbeOutcome = "appended" | "skip-noenv" | "skip-fresh" | "skip-429" | "skip-error";

export async function runProbe(opts: {
  env: Record<string, string | undefined>;
  nowMs: number;
  markerMs: number | null;
  gapS?: number;
  fetchJson: (url: string, authHeader: string) => Promise<FetchResult>;
  append: (row: QuotaGaugeRecord) => void;
  commitMarker?: () => void;
  log?: (msg: string) => void;
}): Promise<ProbeOutcome> {
  const aenv = alibabaEnv(opts.env);
  if (!alibabaEnvReady(aenv)) return "skip-noenv";
  if (!shouldProbe(opts.markerMs, opts.nowMs, opts.gapS)) return "skip-fresh";
  const log = opts.log ?? ((m: string) => console.error(m));
  opts.commitMarker?.();

  let res: FetchResult;
  try {
    res = await opts.fetchJson(buildPromQueryUrl(aenv.promUrl!), basicAuthHeader(aenv.accessKey!, aenv.accessSecret!));
  } catch (e) {
    res = { status: "error", message: e instanceof Error ? e.message : String(e) };
  }

  if (res.status === "rate_limited") {
    log("alibaba-probe-once: HTTP 429 from Prometheus — backing off (skipping this probe)");
    return "skip-429";
  }
  if (res.status === "error") {
    log(`alibaba-probe-once: probe failed (${res.message}) — skipping`);
    return "skip-error";
  }

  const usage = parseModelUsage(res.body);
  if (usage === null) log("alibaba-probe-once: prometheus response unreadable or no total_tokens series — recording an invisible alibaba row");
  const grants = resolveGrants(usage, opts.env);
  for (const row of buildAlibabaRows(usage, grants, opts.nowMs)) opts.append(row);
  return "appended";
}

const DOTENV_KEYS = new Set(['ALIBABA_QUOTA_AK', 'ALIBABA_QUOTA_SK', 'ALIBABA_QUOTA_PROM_URL', 'ALIBABA_QUOTA_GRANTS']);

export function parseDotenv(envFile: string): Record<string, string> {
  const out: Record<string, string> = {};
  if (!existsSync(envFile)) return out;
  for (const raw of readFileSync(envFile, "utf8").split(/\r?\n/)) {
    const m = raw.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)\s*$/);
    if (!m || !DOTENV_KEYS.has(m[1])) continue;
    let v = m[2].trim();
    if ((v.startsWith('"') && v.endsWith('"')) || (v.startsWith("'") && v.endsWith("'"))) v = v.slice(1, -1);
    if (v) out[m[1]] = v;
  }
  return out;
}

export function mainCheckoutRoot(repoRoot: string): string | undefined {
  try {
    const r = Bun.spawnSync(["git", "-C", repoRoot, "rev-parse", "--path-format=absolute", "--git-common-dir"], { stdout: "pipe", stderr: "pipe" });
    if (r.exitCode !== 0) return undefined;
    const commonDir = r.stdout.toString().trim();
    if (!commonDir) return undefined;
    const parent = dirname(commonDir);
    return resolve(parent) !== resolve(repoRoot) ? parent : undefined;
  } catch { return undefined; }
}

export function loadAlibabaEnv(repoRoot: string): Record<string, string | undefined> {
  const merged: Record<string, string | undefined> = {};
  const mainRoot = mainCheckoutRoot(repoRoot);
  if (mainRoot) Object.assign(merged, parseDotenv(join(mainRoot, ".env")));
  Object.assign(merged, parseDotenv(join(repoRoot, ".env")));
  Object.assign(merged, resolveSecrets(repoRoot, ["ALIBABA_QUOTA_AK", "ALIBABA_QUOTA_SK"]));
  for (const [k, v] of Object.entries(process.env)) if (v !== undefined) merged[k] = v;
  return merged;
}

function readMarkerMs(path: string): number | null {
  if (!existsSync(path)) return null;
  const raw = readFileSync(path, "utf8").trim();
  if (!raw) return null;
  const n = Number(raw);
  return Number.isFinite(n) ? n : null;
}

function writeMarkerMs(path: string, nowMs: number): void {
  const dir = dirname(path);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
  writeFileSync(path, String(nowMs), "utf8");
}

async function realFetchJson(url: string, authHeader: string): Promise<FetchResult> {
  try {
    const resp = await fetch(url, { headers: { Authorization: authHeader } });
    if (resp.status === 429) return { status: "rate_limited" };
    if (!resp.ok) return { status: "error", message: `HTTP ${resp.status}` };
    return { status: "ok", body: await resp.text() };
  } catch (e) {
    return { status: "error", message: e instanceof Error ? e.message : String(e) };
  }
}

const REPO_ROOT = fileURLToPath(new URL("../..", import.meta.url));

async function main(): Promise<void> {
  const env = loadAlibabaEnv(REPO_ROOT);
  const nowMs = Date.now();
  const mPath = markerPath(env);
  await runProbe({
    env,
    nowMs,
    markerMs: readMarkerMs(mPath),
    fetchJson: realFetchJson,
    append: (row) => appendQuotaGauge(row, ledgerPath(env)),
    commitMarker: () => writeMarkerMs(mPath, nowMs),
  });
}

if (import.meta.main) {
  main().catch((e) => { console.error(`alibaba-probe-once: fatal: ${e instanceof Error ? e.message : String(e)}`); });
}
