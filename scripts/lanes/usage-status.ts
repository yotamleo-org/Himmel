#!/usr/bin/env bun
// scripts/lanes/usage-status.ts
// Reports both the routing guard verdict and the
// evidence behind it. Output remains guard-compatible in its first two fields:
//   <lane-id> <funded|spent|unknown> <measured ...|unmeasurable ...>
//
// PER-BANK READER CONTRACT. Each bank is measured or unmeasurable
// (with the reason):
//
//   claude — readClaudeBank, live-window gated (unchanged). omitReason or zero
//            readings => unmeasurable; never a fabricated number.
//   codex  — readCodexDisplay, a TTL-gated CACHE read. The
//            source of truth is `codex app-server`
//            (JSON-RPC account/rateLimits/read), captured by the BOUNDED
//            probe scripts/lanes/codex-usage-probe.ts into
//            ${CODEX_USAGE_CACHE:-~/.himmel/cache/codex-bank.json}
//            (the CODEX_USAGE_* names). usage-status
//            runs the probe at most once per stale/missing read, locked,
//            time-boxed and backed off: the
//            probe reaps its own app-server tree, so the bounded run does not
//            leak a process the way an unbounded spawn per call would.
//            Missing/stale/unusable cache after that => unmeasurable naming
//            the remedy (run the probe) — never a fabricated number, never a
//            silent fail-open. resetsAt arrives per limit and stays per limit in
//            both the cache and the detail line.
//
// The deleted sqlite scan, kept as history so nobody resurrects it: every
// prior attempt read `~/.codex/logs_2.sqlite` for a used_percent — that file
// is a LOG database and never contained a quota field, so its eternal
// `unmeasurable` was the right answer to the wrong question. Its hole #1
// (a reading with no window attribution is incomparable across a weekly
// reset) is now closed structurally: the probe captures resetsAt per
// limit, and readCodexBankCache drops any limit whose window already reset.
// spawn-claudex's dispatch preflight read the same file the same way and was
// therefore refusing EVERY claudex dispatch; it now reads this cache too.
// readCodexBank (sessions rollouts, quota-sources.ts) and scripts/lanes/bench/*
// are DIFFERENT consumers of ~/.codex and are intentionally untouched here.
// Do NOT read "mis-route" as "and then it falls through" (still
// true of the funded verdict): the guard's documented fall-through —
// guard-implementor-dispatch.sh lane_funded() "skipping it, not refusing
// toward it" — fires only on `spent`. A `funded` verdict does the OPPOSITE:
// it refuses the in-process Agent dispatch and names that lane.
// The codex funded threshold and spawn-claudex's refuse point are now ONE
// value (funded-max-pct.mjs, default 90), so no 90-98% disagreement band
// remains for codex; other banks keep their 99 default.
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";
import { fileURLToPath } from "node:url";
import { createHash } from "node:crypto";
import {
  defaultClaudeCachePath,
  readClaudeBank,
  readClaudeCacheProvenance,
  type BankId,
  type BankReading,
  type LaneQuotaTargets,
} from "../observability/quota-sources";
import { fundedMaxPctForBank } from "./funded-max-pct.mjs";
import {
  CODEX_USAGE_PROBE_REMEDY,
  formatMeasured,
  formatUnmeasurable,
  guardState,
  readCodexBankCache,
} from "./bank-status-core.mjs";
import { resolveActiveAccessPath, resolveBankTargets } from "./resolve.mjs";

const BANK_IDS = ["claude", "codex"] as const;

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));
const LANES_PATH = process.env.LANES_REGISTRY || join(SCRIPT_DIR, "lanes.json");
const LOCAL_LANES_PATH = join(SCRIPT_DIR, "lanes.local.json");
const CODEX_USAGE_TTL_DEFAULT_SECONDS = 6 * 60 * 60;
const nowMs = Date.now();
const env = process.env;
const home = env.HOME ?? homedir();
const claudeCache = defaultClaudeCachePath(env, process.platform);
const codexBankCachePath = env.CODEX_USAGE_CACHE || join(home, ".himmel", "cache", "codex-bank.json");
const codexBankTtlSeconds = positiveEnvNumber(env.CODEX_USAGE_CACHE_TTL_SECONDS) ?? CODEX_USAGE_TTL_DEFAULT_SECONDS;

function positiveEnvNumber(v: string | undefined): number | null {
  const n = Number(v);
  return Number.isFinite(n) && n > 0 ? n : null;
}

function currentAccountHash(env: NodeJS.ProcessEnv): string | null {
  const configPath = env.CLAUDE_ACCOUNT_CONFIG?.trim() || join(env.HOME ?? homedir(), ".claude.json");
  try {
    const parsed = JSON.parse(readFileSync(configPath, "utf8"));
    const uuid = parsed?.oauthAccount?.accountUuid;
    if (typeof uuid !== "string" || !uuid) return null;
    return createHash("sha256").update(uuid).digest("hex").slice(0, 16);
  } catch {
    return null;
  }
}

function claudeProvenanceSuffix(): string {
  const provenance = readClaudeCacheProvenance(claudeCache);
  if (!provenance) return "";
  const current = currentAccountHash(env);
  const accountState = !provenance.account || !current ? "unknown" : provenance.account === current ? "match" : "MISMATCH";
  const ageSeconds = Math.max(0, Math.round((nowMs - provenance.derivedAtMs) / 1000));
  const producer = provenance.producedBy ?? "unknown";
  return ` provenance=account=${accountState} age=${ageSeconds}s producer=${producer}`;
}

type CodexCacheReading = BankReading & { resetsAt?: number };
type DisplayResult =
  | { kind: "measured"; readings: CodexCacheReading[] }
  | { kind: "unmeasurable"; reason: string };

const REFRESH_BOX_MS = positiveEnvNumber(env.CODEX_USAGE_REFRESH_BOX_MS) ?? 30_000;
const REFRESH_BACKOFF_MS = positiveEnvNumber(env.CODEX_USAGE_REFRESH_BACKOFF_MS) ?? 300_000;
const REFRESH_LOCK_STALE_MS = REFRESH_BOX_MS + 30_000;

function sleepMs(ms: number): void {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function refreshCodexCache(cachePath: string): void {
  if (env.CODEX_USAGE_CACHE && !env.CODEX_USAGE_PROBE_CMD) return;
  const lock = `${cachePath}.refresh.lock`;
  const stamp = `${cachePath}.refresh.attempt`;
  const deadline = Date.now() + REFRESH_BOX_MS;
  try {
    mkdirSync(dirname(cachePath), { recursive: true });
    const stampAt = (): number => { try { return statSync(stamp).mtimeMs; } catch { return 0; } };
    const stampOnEntry = stampAt();
    if (!existsSync(lock) && Date.now() - stampOnEntry < REFRESH_BACKOFF_MS) return;
    for (;;) {
      try {
        mkdirSync(lock);
        if (stampAt() !== stampOnEntry) { rmSync(lock, { recursive: true, force: true }); return; }
        break;
      } catch (error) {
        if (!(typeof error === "object" && error && "code" in error && error.code === "EEXIST")) return;
        if (Date.now() >= deadline) return;
        try {
          if (Date.now() - statSync(lock).mtimeMs > REFRESH_LOCK_STALE_MS) { rmSync(lock, { recursive: true, force: true }); continue; }
        } catch { continue; }
        sleepMs(200);
        if (!existsSync(lock)) return;
      }
    }
  } catch {
    return;
  }
  try {
    writeFileSync(stamp, `${new Date().toISOString()}\n`);
    const remaining = Math.max(1000, deadline - Date.now());
    spawnSync("bun", [join(SCRIPT_DIR, "codex-usage-probe.ts")], {
      env,
      stdio: "ignore",
      timeout: remaining,
      killSignal: "SIGTERM",
    });
  } catch {
  } finally {
    try { rmSync(lock, { recursive: true, force: true }); } catch {}
  }
}

function readCodexDisplay(cachePath: string): DisplayResult {
  const first = readCodexCacheFile(cachePath);
  if (first.kind !== "unmeasurable" || !/cache (missing|stale)/.test(first.reason)) return first;
  refreshCodexCache(cachePath);
  return readCodexCacheFile(cachePath);
}

function readCodexCacheFile(cachePath: string): DisplayResult {
  if (!existsSync(cachePath)) {
    return { kind: "unmeasurable", reason: `codex bank cache missing — ${CODEX_USAGE_PROBE_REMEDY}` };
  }
  let text: string;
  try {
    text = readFileSync(cachePath, "utf8");
  } catch (error) {
    const code = typeof error === "object" && error && "code" in error ? String(error.code) : "I/O error";
    return { kind: "unmeasurable", reason: `codex bank cache unreadable (${code}) — ${CODEX_USAGE_PROBE_REMEDY}` };
  }
  return readCodexBankCache(text, nowMs, codexBankTtlSeconds);
}

function readBank(bank: BankId): DisplayResult {
  if (bank === "codex") return readCodexDisplay(codexBankCachePath);
  const result = readClaudeBank(claudeCache, nowMs);
  return result.omitReason || result.readings.length === 0
    ? { kind: "unmeasurable", reason: result.omitReason || "no live Claude usage window" }
    : { kind: "measured", readings: result.readings };
}

function detail(result: DisplayResult): string {
  if (result.kind === "unmeasurable") return formatUnmeasurable(result.reason);
  return formatMeasured(result.readings);
}

function readLaneRegistry(): { base: object; local: object | null } {
  let base: object = {};
  try { base = JSON.parse(readFileSync(LANES_PATH, "utf8")); } catch { base = {}; }
  if (process.env.LANES_REGISTRY || !existsSync(LOCAL_LANES_PATH)) return { base, local: null };
  try {
    return { base, local: JSON.parse(readFileSync(LOCAL_LANES_PATH, "utf8")) };
  } catch {
    return { base, local: null };
  }
}

const { base, local } = readLaneRegistry();
const targets = resolveBankTargets(base, local, BANK_IDS) as LaneQuotaTargets;
const bankCache = new Map<BankId, DisplayResult>();
let claudeSuffix: string | null = null;
for (const { lane, bank, quota } of targets.withBank) {
  let result = bankCache.get(bank);
  if (!result) {
    try {
      result = readBank(bank);
    } catch (error) {
      const reason = error instanceof Error ? error.message : "unexpected reader failure";
      result = { kind: "unmeasurable", reason };
    }
    bankCache.set(bank, result);
  }
  const active = resolveActiveAccessPath(quota);
  if (!active.ok) {
    process.stderr.write(`bank-status: lane '${lane}': ${active.reason} — guard unknown\n`);
  }
  let line = `${lane} ${guardState(result, active, fundedMaxPctForBank(bank, process.env))} ${detail(result)}`;
  if (bank === "claude") {
    if (claudeSuffix === null) claudeSuffix = claudeProvenanceSuffix();
    line += claudeSuffix;
  }
  process.stdout.write(`${line}\n`);
}
