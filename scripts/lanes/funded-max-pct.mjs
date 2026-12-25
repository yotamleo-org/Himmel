// scripts/lanes/funded-max-pct.mjs
// The ONE refuse/funded threshold for the codex weekly bank, shared by
// usage-status.ts (funded verdict) and the dispatch preflight.
// they used to default to 99 and 90, so at 90-98 % /lanes said
// "funded" while the dispatcher refused. 90 is the dispatcher's refuse point
// (the value that actually protects a worker from dying mid-run), so it wins.
// Extracted so the clamp is unit-testable: usage-status.ts is a
// bun-run CLI with import-time side effects, so it cannot be imported in a test.
//
// Number.isFinite alone accepts negatives (Number.isFinite(-1) === true), which
// made every live bank read "spent" once LANE_FUNDED_MAX_PCT went negative.
// Require a sane 0..100 value; anything else (non-numeric, empty, out of
// range) counts as not set.
import { readFileSync } from 'node:fs';
import { policyConfigPath } from '../lib/policy-home.cjs';

export const DEFAULT_FUNDED_MAX_PCT = 90;

export function parseFundedMaxPct(raw, fallback = DEFAULT_FUNDED_MAX_PCT) {
  const text = String(raw ?? "").trim();
  if (text === "") return fallback;
  const n = Number(text);
  return Number.isFinite(n) && n >= 0 && n <= 100 ? n : fallback;
}

function stationCodexPct() {
  try {
    const raw = JSON.parse(readFileSync(policyConfigPath(), 'utf8')).policy?.FUNDED_MAX_PCT_CODEX;
    const n = typeof raw === 'number' || typeof raw === 'string' ? parseFundedMaxPct(raw, null) : null;
    return n >= 1 ? n : null;
  } catch {
    return null;
  }
}

export function resolveFundedMaxPct(env) {
  return parseFundedMaxPct(env.LANE_FUNDED_MAX_PCT, null)
    ?? parseFundedMaxPct(env.CLAUDEX_USAGE_REFUSE_PCT, null)
    ?? stationCodexPct()
    ?? DEFAULT_FUNDED_MAX_PCT;
}

export const OTHER_BANK_FUNDED_MAX_PCT = 99;

export function fundedMaxPctForBank(bank, env) {
  return bank === 'codex'
    ? resolveFundedMaxPct(env)
    : parseFundedMaxPct(env.LANE_FUNDED_MAX_PCT, OTHER_BANK_FUNDED_MAX_PCT);
}
