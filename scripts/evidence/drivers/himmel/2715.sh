#!/usr/bin/env bash
# verify: fix
# evidence: cr-scores.sh and cr-tune.sh count rows from a sibling zstd ledger archive alongside the live ledger and count an overlapping row once.
# mutate: scripts/handover/cr-scores.sh::n.slice(prefix.length).endsWith(".jsonl.zst")
# not-shown: the live station ledger, symlinked ledger paths, corrupt or empty archives, and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
repo="$(pwd)"
[ -f "$repo/scripts/handover/cr-scores.sh" ] || fail "no cr-scores.sh at this ref."
[ -f "$repo/scripts/handover/cr-tune.sh" ] || fail "no cr-tune.sh at this ref."
command -v zstd >/dev/null 2>&1 || fail "zstd is missing."
command -v node >/dev/null 2>&1 || fail "node is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-scores.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT

ledger="$w/cr-critic-scores.jsonl"
archive="$w/cr-critic-scores.2026-12-10.jsonl.zst"
shared_row='{"kind":"finding","ts":"2026-12-01T10:00:00Z","branch":"b-arch","head":"h1111","model":"arch-critic","finding_id":"a-1","severity":"imp","file":"scripts/a.sh","line":1,"verdict":"agreed"}'
arch_only='{"kind":"finding","ts":"2026-12-01T10:01:00Z","branch":"b-arch","head":"h1111","model":"arch-critic","finding_id":"a-2","severity":"crit","file":"scripts/a.sh","line":2,"verdict":"disproved"}'
live_only='{"kind":"finding","ts":"2026-12-12T10:00:00Z","branch":"b-live","head":"h2222","model":"live-critic","finding_id":"l-1","severity":"imp","file":"scripts/b.sh","line":3,"verdict":"agreed"}'

printf '%s\n%s\n' "$shared_row" "$arch_only" | zstd -cq > "$archive" || fail "cannot pack fixture archive."
printf '%s\n%s\n' "$shared_row" "$live_only" > "$ledger" || fail "cannot write live ledger."
echo "1. Fixture ledger has 2 rows in a packed archive and 2 rows in the live file, with 1 shared row."

scores_out="$(CR_LEDGER="$ledger" bash "$repo/scripts/handover/cr-scores.sh" --json --since 2026-11-01T00:00:00Z --until 2026-12-31T23:59:59Z 2>"$w/scores.err")"
scores_rc=$?
[ "$scores_rc" -eq 0 ] || fail "cr-scores.sh exited $scores_rc."
scores_counts="$(printf '%s' "$scores_out" | node -e '
const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
const by = (s) => (d.rows || []).filter((r) => r.slug === s).reduce((a, r) => [a[0] + r.total, a[1] + r.agreed, a[2] + r.disproved], [0, 0, 0]);
console.log(by("arch-critic").concat(by("live-critic")).join(" "));
')" || fail "cannot read cr-scores.sh JSON output."
read -r s_at s_aa s_ad s_lt s_la s_ld <<< "$scores_counts"
echo "2. cr-scores.sh exited $scores_rc and reported $s_at findings for arch-critic ($s_aa agreed, $s_ad disproved) and $s_lt for live-critic."

tune_out="$(CR_LEDGER="$ledger" bash "$repo/scripts/handover/cr-tune.sh" --json 2>"$w/tune.err")"
tune_rc=$?
[ "$tune_rc" -eq 0 ] || fail "cr-tune.sh exited $tune_rc."
tune_counts="$(printf '%s' "$tune_out" | node -e '
const d = JSON.parse(require("fs").readFileSync(0, "utf8"));
const by = (m) => { const r = (d.models || []).find((x) => x.model === m) || { n: 0, agreed: 0, disproved: 0 }; return [r.n, r.agreed, r.disproved]; };
console.log(by("arch-critic").concat(by("live-critic")).join(" "));
')" || fail "cannot read cr-tune.sh JSON output."
read -r t_at t_aa t_ad t_lt t_la t_ld <<< "$tune_counts"
echo "3. cr-tune.sh exited $tune_rc and reported $t_at findings for arch-critic ($t_aa agreed, $t_ad disproved) and $t_lt for live-critic."

if [ "$s_at" != 2 ] || [ "$s_aa" != 1 ] || [ "$s_ad" != 1 ] || [ "$s_lt" != 1 ] || [ "$s_la" != 1 ] || [ "$s_ld" != 0 ]; then
  fail "cr-scores.sh reported $s_at findings for arch-critic ($s_aa agreed, $s_ad disproved) instead of 2 (1 agreed, 1 disproved)."
fi
if [ "$t_at" != 2 ] || [ "$t_aa" != 1 ] || [ "$t_ad" != 1 ] || [ "$t_lt" != 1 ] || [ "$t_la" != 1 ] || [ "$t_ld" != 0 ]; then
  fail "cr-tune.sh reported $t_at findings for arch-critic ($t_aa agreed, $t_ad disproved) instead of 2 (1 agreed, 1 disproved)."
fi
echo "EVIDENCE-CLAIM holds"
