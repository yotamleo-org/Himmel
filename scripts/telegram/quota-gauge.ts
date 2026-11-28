// scripts/telegram/quota-gauge.ts
// WS9 cross-lane quota-gauge ledger, append helper + reader
// (Task 2 adds the reader; this file ships the path resolver, the record
// schema, and the append helper).
//
// A PASSIVE observability layer: one append-only JSONL ledger keyed by
// lane, ONE read-only reader. Writers piggyback existing touchpoints; this
// module NEVER routes/arms/spawns/blocks (AC10). The ledger rests on atomic
// single-line O_APPEND (AC0 — Windows Git Bash atomicity gate PASSED 5/5).
//
// Byte-identical twin of scripts/lib/quota-gauge-ledger.sh (the bash append
// helper used by the in-hook Claude writer, Task 3): both emit the canonical
// record line in the exact QUOTA_GAUGE_FIELDS order (AC12/T22).
import { appendFileSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { homedir } from "node:os";

export type Lane = "glm" | "codex" | "claude" | "alibaba";

export const QUOTA_GAUGE_FIELDS = [
  "v", "ts", "lane", "source", "used_pct", "window", "reset_at", "tier", "glm_peak", "note",
] as const;

export type QuotaGaugeRecord = {
  v: 1;
  ts: string;
  lane: Lane;
  source: string;
  used_pct: number | null;
  window: string | null;
  reset_at: string | null;
  tier: string | null;
  glm_peak: null;
  note: string | null;
};

export function ledgerPath(env: Record<string, string | undefined> = process.env): string {
  const override = env.HIMMEL_QUOTA_GAUGE_LEDGER;
  if (override && override.trim()) return override;
  const home = env.HOME ?? homedir();
  return join(home, ".himmel", "quota-gauge.jsonl");
}

function jsonStr(s: string): string {
  return '"' + s
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t") + '"';
}

function jsonVal(v: number | string | boolean | null | undefined): string {
  if (v === null || v === undefined) return "null";
  if (typeof v === "number") return String(v);
  if (typeof v === "boolean") return v ? "true" : "false";
  return jsonStr(v);
}

export function serializeQuotaGauge(row: QuotaGaugeRecord): string {
  const vals = [
    jsonVal(row.v),
    jsonStr(row.ts),
    jsonStr(row.lane),
    jsonStr(row.source),
    jsonVal(row.used_pct),
    jsonVal(row.window),
    jsonVal(row.reset_at),
    jsonVal(row.tier),
    "null",
    jsonVal(row.note),
  ];
  const pairs = QUOTA_GAUGE_FIELDS.map((k, i) => `"${k}":${vals[i]}`);
  return "{" + pairs.join(",") + "}";
}

export function appendQuotaGauge(row: QuotaGaugeRecord, path?: string): void {
  const p = path ?? ledgerPath();
  const dir = dirname(p);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
  appendFileSync(p, serializeQuotaGauge(row) + "\n", "utf8");
}

export const LANE_BUDGET_S: Record<Lane, number> = { glm: 120, codex: 3600, claude: 0, alibaba: 3600 };
export const QUOTA_GAUGE_LOOKBACK_N = 500;
const LANES: Lane[] = ["glm", "codex", "claude", "alibaba"];

export type LaneStatus = { lane: Lane; row: QuotaGaugeRecord | null; fresh: boolean; status: "known" | "unknown" };

function laneVerdict(lane: Lane, row: QuotaGaugeRecord, nowMs: number): LaneStatus {
  if (row.used_pct === null || row.used_pct === undefined) return { lane, row, fresh: false, status: "unknown" };
  const ageS = (nowMs - Date.parse(row.ts)) / 1000;
  const fresh = ageS <= LANE_BUDGET_S[lane];
  return { lane, row, fresh, status: fresh ? "known" : "unknown" };
}

export function quotaGaugeRead(p: { path?: string; nowMs?: number; lookbackN?: number } = {}): Record<Lane, LaneStatus> {
  const path = p.path ?? ledgerPath();
  const nowMs = p.nowMs ?? Date.now();
  const lookbackN = p.lookbackN ?? QUOTA_GAUGE_LOOKBACK_N;
  const result: Record<Lane, LaneStatus> = {
    glm: { lane: "glm", row: null, fresh: false, status: "unknown" },
    codex: { lane: "codex", row: null, fresh: false, status: "unknown" },
    claude: { lane: "claude", row: null, fresh: false, status: "unknown" },
    alibaba: { lane: "alibaba", row: null, fresh: false, status: "unknown" },
  };
  if (!existsSync(path)) return result;

  const lines = readFileSync(path, "utf8").split("\n");
  const found = new Set<Lane>();
  let visited = 0;
  for (let i = lines.length - 1; i >= 0; i--) {
    if (found.size === LANES.length || visited >= lookbackN) break;
    const line = lines[i];
    if (line.trim() === "") continue;
    visited++;
    let row: QuotaGaugeRecord;
    try { row = JSON.parse(line) as QuotaGaugeRecord; } catch { continue; }
    const lane = (row as { lane?: unknown }).lane;
    if (lane !== "glm" && lane !== "codex" && lane !== "claude" && lane !== "alibaba") continue;
    if (found.has(lane)) continue;
    found.add(lane);
    result[lane] = laneVerdict(lane, row, nowMs);
  }
  return result;
}
