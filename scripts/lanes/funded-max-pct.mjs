// scripts/lanes/funded-max-pct.mjs
// The ONE refuse/funded threshold for the codex weekly bank, shared by
// usage-status.ts (funded verdict) and the dispatch preflight.
// The default is 99, the same as the other banks: the weekly quota is used to
// the end. A run that dies on the empty bank exits non-zero, so the review
// records no result for it.
// Extracted so the clamp is unit-testable: usage-status.ts is a
// bun-run CLI with import-time side effects, so it cannot be imported in a test.
//
// Number.isFinite alone accepts negatives (Number.isFinite(-1) === true), which
// made every live bank read "spent" once LANE_FUNDED_MAX_PCT went negative.
// Require a sane 0..100 value; fall back to the default on anything else
// (non-numeric, empty, out of range).
export const DEFAULT_FUNDED_MAX_PCT = 99;

export function parseFundedMaxPct(raw, fallback = DEFAULT_FUNDED_MAX_PCT) {
  const text = String(raw ?? "").trim();
  if (text === "") return fallback;
  const n = Number(text);
  return Number.isFinite(n) && n >= 0 && n <= 100 ? n : fallback;
}

export function resolveFundedMaxPct(env) {
  const alias = parseFundedMaxPct(env.CLAUDEX_USAGE_REFUSE_PCT, DEFAULT_FUNDED_MAX_PCT);
  return parseFundedMaxPct(env.LANE_FUNDED_MAX_PCT, alias);
}

export const OTHER_BANK_FUNDED_MAX_PCT = 99;

export function fundedMaxPctForBank(bank, env) {
  return bank === 'codex'
    ? resolveFundedMaxPct(env)
    : parseFundedMaxPct(env.LANE_FUNDED_MAX_PCT, OTHER_BANK_FUNDED_MAX_PCT);
}
