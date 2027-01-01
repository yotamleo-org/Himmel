#!/usr/bin/env bash
# evidence: decision 2123 on the Antigravity lane: --exclude-family anthropic never selects claude-opus-5-5 (a Claude model on a google-antigravity lane is Anthropic), a spent Gemini pool fails over to the third-party pool, the quota probe reads agy usage --json and fails closed on an omitted remaining_fraction and on an agy that is not signed in, and the Claude bank refusal names antigravity-t3 only while the third-party pool has headroom
# verify: feature
# mutate: scripts/lanes/route.mjs::NATIVE_ENTRIES.includes(entry) ? 'anthropic' : null
# not-shown: a live agy reply, every agy here is a stub (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/lanes/route.mjs" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-11591.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"
export HIMMEL_TMP_ROOT="$w/disk"

cat > "$w/family.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = process.argv[2];
const { decide, loadTable } = await import(join(root, 'scripts/lanes/route.mjs'));
const reg = JSON.parse(readFileSync(join(root, 'scripts/lanes/lanes.json'), 'utf8'));
reg.judge_fallback = { order: [{ provider: 'gemini', model: 'claude-opus-5-5' }, { provider: 'gemini', model: 'gemini-4-neon' }] };
for (const lane of reg.lanes.filter((l) => l.id === 'antigravity-t3')) {
  for (const m of lane.models) {
    if (m.id === 'claude-opus-5-5') { delete m.denied_kinds; m.chains = ['api', 'impl', 'think', 'helper']; }
    if (m.id === 'gemini-4-neon') m.chains = ['api', ...m.chains];
  }
}
const up = { up: true, bank: 'open', egress: 'allow' };
const snap = { trust: 'no', class: 'himmel-code', session_trust: 'no', openings: {}, lanes: {
  haiku: up, sonnet: up, opus: up, fable: up, parent: up, api: up,
  'antigravity-t3': { ...up, models: { 'gemini-4-neon': { bank: 'spent' }, 'claude-opus-5-5': { bank: 'open' }, 'claude-sonnet-5-5': { bank: 'open' } } } } };
const ask = { kind: 'judge', api: true, phase: 'first', delta_class: 'trust', head: 'abc1234', exclude_family: 'anthropic' };
const show = (label, r) => console.log(label + ': ' + (r.refusal ? 'refused ' + r.refusal : 'model ' + r.model));
show('excluding anthropic', decide(loadTable(), snap, ask, reg));
const noGoogle = structuredClone(reg);
noGoogle.judge_fallback.order.pop();
show('excluding anthropic, no other family', decide(loadTable(), snap, ask, noGoogle));
show('no exclusion', decide(loadTable(), snap, { ...ask, exclude_family: undefined }, noGoogle));
JS

cat > "$w/pools.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = process.argv[2];
const { runBankStatus } = await import(join(root, 'scripts/lanes/resolve.mjs'));
const reg = JSON.parse(readFileSync(join(root, 'scripts/lanes/lanes.json'), 'utf8'));
const G = 'Gemini Models';
const C = 'Claude and GPT models';
const stub = (pools) => (cmd, args, opts = {}) => {
  if (cmd === 'bun') return 'opus funded measured weekly used=10% free=90%\n';
  const group = opts.env?.GEMINI_QUOTA_GROUP;
  return (group === C ? 'THIRD-PARTY' : 'GEMINI') + '-' + pools[group] + '\n';
};
const read = (pools) => {
  const s = runBankStatus('/x', {}, reg, stub(pools), { probeGemini: true });
  return ['antigravity-t3', 'gemini-4-neon', 'claude-opus-5-5'].map((id) => id + '=' + (s.get(id)?.guardState ?? 'none')).join(' ');
};
console.log('gemini spent: ' + read({ [G]: 'EMPTY', [C]: 'ADMIT' }));
console.log('third-party spent: ' + read({ [G]: 'ADMIT', [C]: 'EMPTY' }));
console.log('both spent: ' + read({ [G]: 'EMPTY', [C]: 'EMPTY' }));
JS

echo "1. --exclude-family anthropic reads the model's vendor, not the lane's provider"
out="$(node "$w/family.mjs" "$tree" 2>&1)" || { echo "$out"; fail "the router did not run"; }
indent() { while IFS= read -r l; do echo "   $l "; done; }; indent <<<"$out"
echo "$out" | grep -qx 'excluding anthropic: model gemini-4-neon' || fail "an excluded anthropic family did not pick the Gemini model over claude-opus-5-5"
echo "$out" | grep -qx 'excluding anthropic, no other family: refused no-lane' || fail "claude-opus-5-5 was offered as outside the excluded anthropic family"
echo "$out" | grep -qx 'no exclusion: model claude-opus-5-5' || fail "control: without the exclusion the Claude model is not served"

echo "2. a spent pool refuses only its models and the lane fails over to the other pool"
out="$(node "$w/pools.mjs" "$tree" 2>&1)" || { echo "$out"; fail "the bank status did not run"; }
indent <<<"$out"
echo "$out" | grep -qx 'gemini spent: antigravity-t3=funded gemini-4-neon=spent claude-opus-5-5=funded' || fail "a spent Gemini pool did not fail over to the third-party pool"
echo "$out" | grep -qx 'third-party spent: antigravity-t3=funded gemini-4-neon=funded claude-opus-5-5=spent' || fail "a spent third-party pool closed the Gemini models"
echo "$out" | grep -qx 'both spent: antigravity-t3=spent gemini-4-neon=spent claude-opus-5-5=spent' || fail "both pools spent did not close the lane"

echo "3. agy usage --json: omitted remaining_fraction and a signed-out agy fail closed"
probe() {
    GEMINI_QUOTA_AGY="$1" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW=1795000000 GEMINI_QUOTA_STATE_FILE="$w/gq-state" \
        bash "$tree/scripts/lib/gemini-quota-probe.sh" 2>/dev/null
}
printf '{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","reset_time":"2026-11-30T20:10:26Z"}]}]}}}' > "$w/nofrac.json"
printf '#!/bin/sh\necho "$*" > "%s/argv"\ncat "%s"\n' "$w" "$w/nofrac.json" > "$w/agy-nofrac"
printf '#!/bin/sh\necho "Please sign in to view account usage" >&2\nexit 1\n' > "$w/agy-signin"
chmod +x "$w/agy-nofrac" "$w/agy-signin"
v="$(probe "$w/agy-nofrac")"; rc=$?
echo "   omitted remaining_fraction: rc=$rc $v"
[ "$rc" -eq 2 ] && [ "$v" = "GEMINI-UNKNOWN reason=unreadable-usage-json" ] || fail "an omitted remaining_fraction was not refused as unreadable"
[ "$(cat "$w/argv")" = "usage --json" ] || fail "the probe did not run the native 'agy usage --json'"
v="$(probe "$w/agy-signin")"; rc=$?
echo "   agy not signed in:          rc=$rc $v"
[ "$rc" -eq 2 ] && [ "$v" = "GEMINI-UNKNOWN reason=agy-not-signed-in" ] || fail "a signed-out agy was not refused with its own reason"

echo "4. the Claude bank refusal names antigravity-t3 only while the third-party pool has headroom"
sut="$tree/scripts/lib/usage-preflight.sh"
export HOME="$w/home"; mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-ev-11591"}}' > "$HOME/.claude.json"
# shellcheck source=scripts/lib/usage-cache-identity.sh
. "$tree/scripts/lib/usage-cache-identity.sh" || fail "no account identity helper"
acct="$(current_account_hash)"
now="$(date +%s)"
noop="$w/noop.sh"; printf '%s\n' '#!/usr/bin/env bash' 'true' > "$noop"; chmod +x "$noop"
pool_stub() {
    printf '{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"id":"third-party-weekly","window":"weekly","remaining_fraction":%s,"reset_time":"2026-11-30T20:10:26Z"}]}]}}}' "$1" > "$w/pool.json"
    printf '#!/bin/sh\ncat "%s"\n' "$w/pool.json" > "$w/agy-pool"; chmod +x "$w/agy-pool"
}
refuse() {
    printf '{"account":"%s","five_hour":{"utilization":90},"seven_day":{"utilization":20},"primaries_refreshed_at":%s}' "$acct" "$now" > "$w/c.json"
    rm -f "$w/gq-state" "$w/gq-state.third-party"
    CADENCE_USAGE_CACHE="$w/c.json" CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_MAX_PCT=85 CADENCE_USAGE_MAX_AGE=600 \
        CADENCE_USAGE_LEDGER="$w/ledger.jsonl" CADENCE_USAGE_WORKER=ev11591 CADENCE_USAGE_LANE=native \
        CADENCE_USAGE_STATUS_CMD="$noop" FLEET_PS_CMD="$noop" HIMMEL_FLEET_SLOTS="$w/slots" HIMMEL_FLEET_CAP=4 \
        GEMINI_QUOTA_AGY="$1" GEMINI_QUOTA_TEST_MODE=1 GEMINI_QUOTA_NOW=1795000000 GEMINI_QUOTA_STATE_FILE="$w/gq-state" \
        bash "$sut" </dev/null 2>"$w/err.log"
}
pool_stub 0.9
v="$(refuse "$w/agy-pool")"
echo "   third-party pool open: $v "; grep -h 'THIRD-PARTY-ADMIT' "$w/err.log" | sed 's/^/   /'
[ "$v" = SKIPPED-BANK ] || fail "an over-threshold Claude bank was not refused"
grep -q 'THIRD-PARTY-ADMIT: lane antigravity-t3 (antigravity-third-party pool' "$w/err.log" || fail "the refusal did not name antigravity-t3 while its third-party pool had headroom"
pool_stub 0
v="$(refuse "$w/agy-pool")"
echo "   both banks exhausted:  $v"
[ "$v" = SKIPPED-BANK ] || fail "an over-threshold Claude bank was not refused"
grep -q 'antigravity-t3' "$w/err.log" && fail "the refusal named a lane although both banks were exhausted"
v="$(refuse "$w/no-agy")"
echo "   third-party unreadable: $v"
[ "$v" = SKIPPED-BANK ] || fail "an over-threshold Claude bank was not refused"
grep -q 'antigravity-t3' "$w/err.log" && fail "the refusal named a lane although the third-party pool was unreadable"

echo "EVIDENCE-CLAIM holds"
