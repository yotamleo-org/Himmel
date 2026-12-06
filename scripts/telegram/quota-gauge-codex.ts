// scripts/telegram/quota-gauge-codex.ts
// WS9 Codex lane probe. Parse the primary (5h) and secondary
// (weekly) banks' used_percent + reset_at out of a ~/.codex/logs_2.sqlite*
// rate-limit blob and build canonical quota-gauge rows. A best-effort
// PIGGYBACK on the (rare) hermes Codex dispatch: no standalone lean-invoke
// command (F5, YAGNI until a reader consumes it), no new poll. Pure parse +
// row-build are fixture-tested here; the thin append is wired at the hermes
// Codex dispatch touchpoint (deferred, see Task 4 verify / PR body: no such
// touchpoint on main yet, and a parallel change owns the hermes Codex
// surface).
import type { QuotaGaugeRecord } from "./quota-gauge";

export type CodexBank = { usedPct: number; resetAtMs: number | null };

export type ParsedCodex = { primary: CodexBank | null; secondary: CodexBank | null };

function parseBank(blob: string, bank: "primary" | "secondary"): CodexBank | null {
  const matches = [...blob.matchAll(new RegExp(`"${bank}"\\s*:\\s*\\{([^}]*)\\}`, "g"))];
  if (matches.length === 0) return null;
  const body = matches[matches.length - 1][1];
  const up = body.match(/"used_percent"\s*:\s*([0-9]+(?:\.[0-9]+)?)/);
  if (!up) return null;
  const usedPct = Number(up[1]);
  if (!Number.isFinite(usedPct)) return null;
  let resetAtMs: number | null = null;
  const ra = body.match(/"reset_at"\s*:\s*([0-9]+)/);
  if (ra) {
    const secs = Number(ra[1]);
    if (Number.isFinite(secs)) resetAtMs = secs * 1000;
  }
  return { usedPct, resetAtMs };
}

export function parseCodexUsage(blob: string): ParsedCodex | null {
  const primary = parseBank(blob, "primary");
  const secondary = parseBank(blob, "secondary");
  if (primary === null && secondary === null) return null;
  return { primary, secondary };
}

function isoOrNull(ms: number | null): string | null {
  return ms === null ? null : new Date(ms).toISOString();
}

export function buildCodexRows(parsed: ParsedCodex | null, nowMs: number): QuotaGaugeRecord[] {
  const ts = new Date(nowMs).toISOString();
  if (parsed === null) {
    return [{ v: 1, ts, lane: "codex", source: "invisible", used_pct: null, window: null, reset_at: null, tier: null, glm_peak: null, note: "~/.codex/logs_2.sqlite unreadable" }];
  }
  const rows: QuotaGaugeRecord[] = [];
  if (parsed.primary) {
    rows.push({ v: 1, ts, lane: "codex", source: "codex-sqlite", used_pct: parsed.primary.usedPct, window: "5h", reset_at: isoOrNull(parsed.primary.resetAtMs), tier: "pro", glm_peak: null, note: null });
  }
  if (parsed.secondary) {
    rows.push({ v: 1, ts, lane: "codex", source: "codex-sqlite", used_pct: parsed.secondary.usedPct, window: "weekly", reset_at: isoOrNull(parsed.secondary.resetAtMs), tier: "pro", glm_peak: null, note: null });
  }
  if (rows.length === 0) {
    return [{ v: 1, ts, lane: "codex", source: "invisible", used_pct: null, window: null, reset_at: null, tier: null, glm_peak: null, note: "~/.codex/logs_2.sqlite unreadable" }];
  }
  return rows;
}

export function codexProbeAppend(readBlob: () => string, nowMs: number, append: (row: QuotaGaugeRecord) => void): void {
  let blob = "";
  try { blob = readBlob(); } catch { blob = ""; }
  const parsed = blob ? parseCodexUsage(blob) : null;
  if (parsed === null) console.error("quota-gauge-codex: ~/.codex/logs_2.sqlite unreadable or no primary/secondary used_percent — recording an invisible codex row");
  for (const row of buildCodexRows(parsed, nowMs)) append(row);
}
