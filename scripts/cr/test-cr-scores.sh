#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C intentional in check() and final assert
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/../.." && pwd)"; CS="$REPO/scripts/handover/cr-scores.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; L="$tmp/ledger.jsonl"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grepq "$2" -F "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() { grepq "${2//"$tmp"/TMP}" -F "$3" && { echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)); } || echo "ok - $1"; }

{
  echo '{"kind":"finding","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H1","model":"alpha","finding_id":"a-1","severity":"critical","file":"f","line":1,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:01Z","branch":"b","head":"H1","model":"alpha","finding_id":"a-2","severity":"major","file":"f","line":2,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:02Z","branch":"b","head":"H1","model":"alpha","finding_id":"a-3","severity":"minor","file":"f","line":3,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:03Z","branch":"b","head":"H1","model":"alpha","finding_id":"a-4","severity":"minor","file":"f","line":4,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:04Z","branch":"b","head":"H2","model":"alpha","finding_id":"a-5","severity":"major","file":"f","line":5,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:05Z","branch":"b","head":"H2","model":"alpha","finding_id":"a-6","severity":"major","file":"f","line":6,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:06Z","branch":"b","head":"H2","model":"alpha","finding_id":"a-7","severity":"critical","file":"f","line":7,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:07Z","branch":"b","head":"H2","model":"alpha","finding_id":"a-8","severity":"minor","file":"f","line":8,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:08Z","branch":"b","head":"H3","model":"alpha","finding_id":"a-9","severity":"major","file":"f","line":9,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:09Z","branch":"b","head":"H3","model":"alpha","finding_id":"a-10","severity":"minor","file":"f","line":10,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:10Z","branch":"b","head":"H3","model":"alpha","finding_id":"a-11","severity":"critical","file":"f","line":11,"verdict":"conflict"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:00:11Z","branch":"b","head":"H3","model":"alpha","finding_id":"a-12","severity":"minor","file":"f","line":12,"verdict":"unaddressed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:00Z","branch":"b","head":"H1","model":"beta","finding_id":"b-1","severity":"critical","file":"f","line":1,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:01Z","branch":"b","head":"H1","model":"beta","finding_id":"b-2","severity":"major","file":"f","line":2,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:02Z","branch":"b","head":"H1","model":"beta","finding_id":"b-3","severity":"minor","file":"f","line":3,"verdict":"agreed"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:03Z","branch":"b","head":"H2","model":"beta","finding_id":"b-4","severity":"major","file":"f","line":4,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:04Z","branch":"b","head":"H2","model":"beta","finding_id":"b-5","severity":"minor","file":"f","line":5,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:05Z","branch":"b","head":"H2","model":"beta","finding_id":"b-6","severity":"critical","file":"f","line":6,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:06Z","branch":"b","head":"H2","model":"beta","finding_id":"b-7","severity":"major","file":"f","line":7,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:07Z","branch":"b","head":"H3","model":"beta","finding_id":"b-8","severity":"minor","file":"f","line":8,"verdict":"disproved"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:08Z","branch":"b","head":"H3","model":"beta","finding_id":"b-9","severity":"critical","file":"f","line":9,"verdict":"conflict"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:09Z","branch":"b","head":"H3","model":"beta","finding_id":"b-10","severity":"major","file":"f","line":10,"verdict":"conflict"}'
  echo '{"kind":"finding","ts":"2026-01-01T00:01:10Z","branch":"b","head":"H3","model":"beta","finding_id":"b-11","severity":"minor","file":"f","line":11,"verdict":"unaddressed"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H1","model":"alpha","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H2","model":"alpha","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H3","model":"alpha","status":"unavailable"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H4","model":"alpha","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H1","model":"beta","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H2","model":"beta","status":"ok"}'
  echo '{"kind":"usage","ts":"2026-01-01T00:02:00Z","branch":"b","head":"H1","model":"codex","prompt_chars":4000,"response_chars":800,"est_prompt_tokens":1000,"est_completion_tokens":200,"est_total_tokens":1200,"estimated":true}'
  echo '{"kind":"usage","ts":"2026-01-01T00:02:01Z","branch":"b","head":"H2","model":"codex","prompt_chars":2000,"response_chars":400,"est_prompt_tokens":500,"est_completion_tokens":100,"est_total_tokens":600,"estimated":true}'
  echo '{"kind":"usage","ts":"2026-01-01T00:02:02Z","branch":"b","head":"H1","model":"alpha","prompt_chars":1200,"response_chars":400,"est_prompt_tokens":300,"est_completion_tokens":100,"est_total_tokens":400,"estimated":true}'
} >> "$L"

out="$(CR_LEDGER="$L" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" 2>&1)"

contains "alpha agreed% contains 67" "$out" "67%"
contains "beta agreed% contains 27" "$out" "27%"

contains "alpha avail% contains 75" "$out" "75%"
contains "beta avail% contains 100" "$out" "100%"

contains "banner says machine-local" "$out" "machine-local"
contains "banner names the ledger path" "$out" "ledger: $L"
contains "banner counts rows" "$out" "$(wc -l < "$L" | tr -d ' ') row(s)"
contains "banner gives the first row date" "$out" "since 2026-01-01"
bb_out="$(CR_LEDGER="$L" bash "$CS" --by-branch 2>&1)"
contains "by-branch carries the banner too" "$bb_out" "machine-local"

lineage_ledger="$tmp/with-lineage.jsonl"
{
  printf '%s\n' '{"kind":"lineage","branch":"b","kind_of":"model","family":"google","model":"gemini-4-neon","source":"t3:fixture","actor":"launcher"}' || exit 1
  cat "$L"
} > "$lineage_ledger" || exit 1
check "augmented scorecard fixture contains exactly one lineage row" "$(grep -cF '"kind":"lineage"' "$lineage_ledger")" 1
lineage_out="$(CR_LEDGER="$lineage_ledger" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" 2>&1)"
check "lineage changes neither the scorecard banner nor the scores" "${lineage_out//"$lineage_ledger"/"$L"}" "$out"

not_contains "no drop advice for beta" "$out" "consider dropping beta"
contains "the all-time table is labelled history" "$out" "=== History: all-time"

not_contains "no drop advice for alpha" "$out" "consider dropping alpha"

empty="$tmp/empty.jsonl"
touch "$empty"
empty_out="$(CR_LEDGER="$empty" bash "$CS" 2>&1)"
empty_rc=$?
check "empty ledger exit 0" "$empty_rc" "0"
contains "empty ledger friendly message" "$empty_out" "no critic scores"
contains "empty ledger says history may be gone" "$empty_out" "machine-local"

missing_out="$(CR_LEDGER="$tmp/nonexistent.jsonl" bash "$CS" 2>&1)"
missing_rc=$?
check "missing ledger exit 0" "$missing_rc" "0"
contains "missing ledger friendly message" "$missing_out" "no critic scores"

L2="$tmp/small.jsonl"
for i in 1 2 3 4 5 6 7 8 9; do
  echo "{\"kind\":\"finding\",\"ts\":\"2026-01-01T00:00:0${i}Z\",\"branch\":\"b\",\"head\":\"H1\",\"model\":\"gamma\",\"finding_id\":\"g-${i}\",\"severity\":\"minor\",\"file\":\"f\",\"line\":${i},\"verdict\":\"disproved\"}" >> "$L2"
done
small_out="$(CR_LEDGER="$L2" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" 2>&1)"
not_contains "no drop advice for gamma (below CR_SCORES_MIN_N)" "$small_out" "consider dropping gamma"

win_out="$(CR_LEDGER="$L" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" --window 2 2>&1)"
contains "window section header present" "$win_out" "Last-2-PRs"
contains "all-time alpha total 12 appears" "$win_out" "12"
contains "windowed alpha shows different agreed pct" "$win_out" "0%"

contains "usage section header present" "$out" "Usage (estimated tokens"
contains "usage codex row present" "$out" "codex"
contains "usage codex est_total 1800" "$out" "1800"
contains "usage cumulative line (2200 over 3)" "$out" "cumulative: est_total=2200 over 3"

check "usage-only model absent from score tables" "$(echo "$out" | grep -c '^codex')" "1"

not_contains "no usage section without usage records" "$small_out" "Usage (estimated tokens"

L3="$tmp/partial-usage.jsonl"
echo '{"kind":"usage","ts":"2026-01-01T00:00:00Z","branch":"b","head":"H1","model":"codex"}' > "$L3"
partial_out="$(CR_LEDGER="$L3" bash "$CS" 2>&1)"
not_contains "partial usage record produces no NaN" "$partial_out" "NaN"
contains "partial usage record cumulative is 0" "$partial_out" "cumulative: est_total=0 over 1"

L4="$tmp/persp-scores.jsonl"
{
  echo '{"kind":"finding","ts":"2026-02-01T00:00:00Z","branch":"b","head":"MH1","model":"mix","finding_id":"x-1","severity":"major","file":"f","line":1,"verdict":"agreed","artifact":"diff","perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-02-01T00:00:01Z","branch":"b","head":"MH2","model":"mix","finding_id":"x-2","severity":"major","file":"f","line":2,"verdict":"agreed","artifact":"diff","perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-02-01T00:00:02Z","branch":"b","head":"MH3","model":"mix","finding_id":"x-3","severity":"major","file":"f","line":3,"verdict":"agreed","artifact":"diff","perspective":"on"}'
  echo '{"kind":"finding","ts":"2026-02-01T00:00:03Z","branch":"b","head":"MH4","model":"mix","finding_id":"x-4","severity":"major","file":"f","line":4,"verdict":"disproved","artifact":"diff","perspective":"on"}'
} >> "$L4"
mix_all="$(CR_LEDGER="$L4" bash "$CS" 2>&1)"
contains "mix unfiltered agreed 75" "$mix_all" "75%"
mix_on="$(CR_LEDGER="$L4" bash "$CS" --perspective on 2>&1)"
contains "mix perspective-on agreed 50" "$mix_on" "50%"
not_contains "mix perspective-on excludes off records (no 75)" "$mix_on" "75%"
mix_off="$(CR_LEDGER="$L4" bash "$CS" --perspective off 2>&1)"
contains "mix perspective-off agreed 100" "$mix_off" "100%"
L5="$tmp/artifact-scores.jsonl"
{
  echo '{"kind":"finding","ts":"2026-02-01T00:00:00Z","branch":"b","head":"AH1","model":"amix","finding_id":"y-1","severity":"major","file":"f","line":1,"verdict":"agreed","artifact":"diff","perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-02-01T00:00:01Z","branch":"b","head":"AH2","model":"amix","finding_id":"y-2","severity":"major","file":"f","line":2,"verdict":"agreed","artifact":"spec","perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-02-01T00:00:02Z","branch":"b","head":"AH3","model":"amix","finding_id":"y-3","severity":"major","file":"f","line":3,"verdict":"disproved","artifact":"spec","perspective":"off"}'
} >> "$L5"
spec_out="$(CR_LEDGER="$L5" bash "$CS" --artifact spec 2>&1)"
contains "artifact-spec agreed 50" "$spec_out" "50%"
off_legacy="$(CR_LEDGER="$L" bash "$CS" --perspective off 2>&1)"
contains "legacy records coerce to perspective off (alpha 67 present)" "$off_legacy" "67%"
on_legacy="$(CR_LEDGER="$L" bash "$CS" --perspective on 2>&1)"
not_contains "legacy records absent from perspective on (no 67)" "$on_legacy" "67%"

not_contains "no breakdown section on a reason-less ledger" "$out" "Unavailability breakdown"

L6="$tmp/reason-scores.jsonl"
{
  echo '{"kind":"avail","ts":"2026-03-01T00:00:00Z","branch":"b","head":"RH1","model":"glm","status":"ok"}'
  echo '{"kind":"avail","ts":"2026-03-01T00:00:01Z","branch":"b","head":"RH2","model":"glm","status":"unavailable","reason":"quota-5h"}'
  echo '{"kind":"avail","ts":"2026-03-01T00:00:02Z","branch":"b","head":"RH3","model":"glm","status":"unavailable","reason":"quota-5h"}'
  echo '{"kind":"avail","ts":"2026-03-01T00:00:03Z","branch":"b","head":"RH4","model":"glm","status":"unavailable","reason":"auth"}'
  echo '{"kind":"avail","ts":"2026-03-01T00:00:04Z","branch":"b","head":"RH5","model":"codex","status":"unavailable","reason":"timeout"}'
} >> "$L6"
reason_out="$(CR_LEDGER="$L6" bash "$CS" 2>&1)"
contains "breakdown section header present" "$reason_out" "Unavailability breakdown"
contains "breakdown counts glm/quota-5h=2" "$reason_out" "glm                     quota-5h          2"
contains "breakdown counts glm/auth=1" "$reason_out" "glm                     auth              1"
contains "breakdown counts codex/timeout=1" "$reason_out" "codex                   timeout           1"
contains "existing avail table unaffected by reason field (glm 25%)" "$reason_out" "25%"

L7="$tmp/reason-empty.jsonl"
echo '{"kind":"avail","ts":"2026-03-01T00:00:00Z","branch":"b","head":"EH1","model":"m","status":"unavailable","reason":""}' > "$L7"
empty_reason_out="$(CR_LEDGER="$L7" bash "$CS" 2>&1)"
not_contains "empty-string reason does not trigger breakdown section" "$empty_reason_out" "Unavailability breakdown"

LB="$tmp/by-branch.jsonl"
{
  for h in BH1 BH2 BH3; do
    echo '{"kind":"avail","ts":"2026-04-01T00:00:00Z","branch":"feat/costly","head":"'"$h"'","model":"coderabbit","status":"ok"}'
    echo '{"kind":"avail","ts":"2026-04-01T00:00:00Z","branch":"feat/costly","head":"'"$h"'","model":"codex","status":"ok"}'
  done
  echo '{"kind":"avail","ts":"2026-04-01T00:00:00Z","branch":"feat/cheap","head":"CH1","model":"codex","status":"unavailable","reason":"timeout"}'
  echo '{"kind":"finding","ts":"2026-04-01T00:00:00Z","branch":"feat/costly","head":"BH1","model":"codex","finding_id":"codex-1","severity":"imp","file":"f","line":1,"verdict":"agreed"}'
  echo '{"kind":"usage","ts":"2026-04-01T00:00:00Z","branch":"feat/costly","head":"BH1","model":"codex","est_total_tokens":4242}'
} > "$LB"
bb_out="$(CR_LEDGER="$LB" bash "$CS" --by-branch 2>&1)"
contains "by-branch reports the costly branch" "$bb_out" "feat/costly"
contains "by-branch counts one call per (head, model)" "$bb_out" "3 round(s), 6 critic call(s), 1 finding(s) recorded"
contains "by-branch counts a FAILED call as spend too" "$bb_out" "1 round(s), 1 critic call(s), 0 finding(s) recorded"
contains "by-branch carries the token estimate" "$bb_out" "4242"
contains "by-branch names the most expensive branch" "$bb_out" "Most expensive branch: feat/costly"

bb_one="$(CR_LEDGER="$LB" bash "$CS" --by-branch feat/cheap 2>&1)"
contains "branch filter keeps the requested branch" "$bb_one" "feat/cheap"
not_contains "branch filter excludes other branches" "$bb_one" "feat/costly"
not_contains "branch filter drops the cross-branch superlative" "$bb_one" "Most expensive branch"

bb_none="$(CR_LEDGER="$LB" bash "$CS" --by-branch feat/does-not-exist 2>&1)"
contains "unknown branch says so" "$bb_none" "no review spend recorded for branch feat/does-not-exist"

bb_flag="$(CR_LEDGER="$LB" bash "$CS" --by-branch --window 5 2>&1)"
contains "--by-branch does not eat a following flag" "$bb_flag" "feat/costly"

LBN="$tmp/by-branch-nobranch.jsonl"
echo '{"kind":"avail","ts":"2026-04-01T00:00:00Z","head":"NH1","model":"codex","status":"ok"}' > "$LBN"
bb_nb="$(CR_LEDGER="$LBN" bash "$CS" --by-branch 2>&1)"
contains "branch-less records are not attributed" "$bb_nb" "no branch-attributed review spend recorded yet"

base_out="$(CR_LEDGER="$L" bash "$CS" 2>&1)"
not_contains "default output does not gain the spend table" "$base_out" "Review spend per branch"

LU="$tmp/by-branch-unadjudicated.jsonl"
{
  echo '{"kind":"finding","ts":"2026-05-01T00:00:00Z","branch":"feat/wedge","head":"QH1","model":"codex","finding_id":"w-old","severity":"sug","file":"f","line":1,"verdict":""}'
  echo '{"kind":"avail","ts":"2026-05-01T00:00:01Z","branch":"feat/wedge","head":"QH1","model":"codex","status":"ok"}'
  echo '{"kind":"finding","ts":"2026-05-01T00:01:00Z","branch":"feat/wedge","head":"QH2","model":"codex","finding_id":"w-1","severity":"sug","file":"f","line":2,"verdict":""}'
  echo '{"kind":"finding","ts":"2026-05-01T00:01:01Z","branch":"feat/wedge","head":"QH2","model":"codex","finding_id":"w-2","severity":"sug","file":"f","line":3,"verdict":""}'
  echo '{"kind":"finding","ts":"2026-05-01T00:01:02Z","branch":"feat/wedge","head":"QH2","model":"codex","finding_id":"w-3","severity":"imp","file":"f","line":4,"verdict":"disproved"}'
  echo '{"kind":"amend","ts":"2026-05-01T00:01:03Z","branch":"feat/wedge","target_head":"QH2","finding_id":"w-2","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"adjudicated"}'
  echo '{"kind":"avail","ts":"2026-05-01T00:01:04Z","branch":"feat/wedge","head":"QH2","model":"codex","status":"ok"}'
  echo '{"kind":"finding","ts":"2026-05-02T00:00:00Z","branch":"feat/clean","head":"RH1","model":"codex","finding_id":"c-1","severity":"sug","file":"f","line":1,"verdict":"agreed"}'
  echo '{"kind":"avail","ts":"2026-05-02T00:00:01Z","branch":"feat/clean","head":"RH1","model":"codex","status":"ok"}'
} > "$LU"
lu_out="$(CR_LEDGER="$LU" bash "$CS" --by-branch 2>&1)"
contains "unadjudicated count for feat/wedge (1 at latest head; old-head and amended findings excluded)" "$lu_out" "1 unadjudicated at latest head"
contains "unadjudicated count for feat/clean (0, fully adjudicated)" "$lu_out" "0 unadjudicated at latest head"
contains "repo-wide unadjudicated total across both branches" "$lu_out" "Unadjudicated at latest head: 1 finding(s) across 2 branch(es)."
lu_one="$(CR_LEDGER="$LU" bash "$CS" --by-branch feat/wedge 2>&1)"
contains "branch-filtered report still shows the per-branch unadjudicated count" "$lu_one" "1 unadjudicated at latest head"
not_contains "branch filter drops the repo-wide unadjudicated total" "$lu_one" "Unadjudicated at latest head"

LA="$tmp/amend-scores.jsonl"
{
  echo '{"kind":"finding","ts":"2026-06-01T00:00:00Z","branch":"b","head":"AMH1","model":"delta","finding_id":"d-1","severity":"major","file":"f","line":1,"verdict":""}'
  echo '{"kind":"amend","ts":"2026-06-01T00:00:01Z","branch":"b","target_head":"AMH1","finding_id":"d-1","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"adjudicated"}'
  echo '{"kind":"finding","ts":"2026-06-01T00:00:02Z","branch":"b","head":"AMH1","model":"delta","finding_id":"d-2","severity":"minor","file":"f","line":2,"verdict":""}'
  echo '{"kind":"finding","ts":"2026-06-01T00:00:03Z","branch":"b","head":"AMH1","model":"delta","finding_id":"d-3","severity":"minor","file":"f","line":3,"verdict":""}'
  echo '{"kind":"amend","ts":"2026-06-01T00:00:04Z","branch":"b","target_head":"WRONG-HEAD","finding_id":"d-3","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"adjudicated"}'
} > "$LA"
amend_out="$(CR_LEDGER="$LA" bash "$CS" 2>&1)"
contains "amend-merged finding counts as agreed; total stays 3 (denominator untouched)" \
  "$amend_out" "delta                   3        33%"

not_contains "amend-merged finding does not make delta 100pct agreed" "$amend_out" "delta                   3        100%"

LD="$tmp/drop-amend-scores.jsonl"
{
  for i in 1 2 3 4 5 6 7 8; do
    echo "{\"kind\":\"finding\",\"ts\":\"2026-06-02T00:00:0${i}Z\",\"branch\":\"b\",\"head\":\"DH1\",\"model\":\"codex\",\"finding_id\":\"dc-${i}\",\"severity\":\"minor\",\"file\":\"f\",\"line\":${i},\"verdict\":\"\"}" >> "$LD"
    echo "{\"kind\":\"amend\",\"ts\":\"2026-06-02T00:00:1${i}Z\",\"branch\":\"b\",\"target_head\":\"DH1\",\"finding_id\":\"dc-${i}\",\"artifact\":\"diff\",\"perspective\":\"off\",\"set\":{\"verdict\":\"agreed\"},\"reason\":\"adjudicated\"}" >> "$LD"
  done
  for i in 9 10 11 12; do
    echo "{\"kind\":\"finding\",\"ts\":\"2026-06-02T00:01:$(printf '%02d' "$i")Z\",\"branch\":\"b\",\"head\":\"DH1\",\"model\":\"codex\",\"finding_id\":\"dc-${i}\",\"severity\":\"minor\",\"file\":\"f\",\"line\":${i},\"verdict\":\"\"}" >> "$LD"
  done
}
drop_amend_out="$(CR_LEDGER="$LD" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" 2>&1)"
not_contains "merged verdicts above threshold suppress drop advice for codex" "$drop_amend_out" "consider dropping codex"
contains "codex merged agreed% shows 67" "$drop_amend_out" "67%"

LF="$tmp/fixed-scores.jsonl"
for i in 1 2 3 4 5 6 7 8 9 10; do
  echo "{\"kind\":\"finding\",\"ts\":\"2026-07-01T00:00:$(printf '%02d' "$i")Z\",\"branch\":\"b\",\"head\":\"FH1\",\"model\":\"epsilon\",\"finding_id\":\"e-${i}\",\"severity\":\"minor\",\"file\":\"f\",\"line\":${i},\"verdict\":\"fixed\"}" >> "$LF"
done
fixed_out="$(CR_LEDGER="$LF" CR_SCORES_DROP_BELOW=40 CR_SCORES_MIN_N=10 bash "$CS" 2>&1)"
not_contains "all-fixed critic gets NO drop advice" "$fixed_out" "consider dropping epsilon"
contains "all-fixed critic shows 100% agreed" "$fixed_out" "100%"

LS="$tmp/ledger-with-score.jsonl"
L="$L" LS="$LS" node -e '
const fs=require("fs"), rows=fs.readFileSync(process.env.L,"utf8").split("\n").filter(Boolean).map(JSON.parse);
const first={}; for(const r of rows){ if(r.head&&(!first[r.head]||r.ts<first[r.head])) first[r.head]=r.ts; }
const extra=Object.keys(first).map(h=>JSON.stringify({kind:"score",ts:first[h],branch:"b",head:h,model:"alpha",critical:0,important:0,suggestions:0,raw_path:"/r/"+h+".raw"}));
fs.writeFileSync(process.env.LS, extra.join("\n")+"\n"+rows.map(r=>JSON.stringify(r)).join("\n")+"\n");'
check "score rows are present in the augmented fixture" "$(grep -c '"kind":"score"' "$LS" | tr -d ' ')" "$(L="$L" node -e 'const s=new Set(require("fs").readFileSync(process.env.L,"utf8").split("\n").filter(Boolean).map(JSON.parse).map(r=>r.head).filter(Boolean));console.log(s.size)')"
check "cr-scores output is identical with score rows present" "$(CR_LEDGER="$LS" bash "$CS" 2>&1 | sed "s#$LS#LEDGER#")" "$(CR_LEDGER="$L" bash "$CS" 2>&1 | sed "s#$L#LEDGER#")"
check "cr-scores --by-branch output is identical with score rows present" "$(CR_LEDGER="$LS" bash "$CS" --by-branch 2>&1 | sed "s#$LS#LEDGER#")" "$(CR_LEDGER="$L" bash "$CS" --by-branch 2>&1 | sed "s#$L#LEDGER#")"

LP="$tmp/pr-window.jsonl"
{
  echo '{"kind":"finding","ts":"2026-10-01T00:00:00Z","branch":"p1","head":"A1","model":"gamma","finding_id":"g-1","severity":"sug","file":"f","line":1,"verdict":"fixed","pr":101,"thread_id":"T1"}'
  echo '{"kind":"finding","ts":"2026-10-01T01:00:00Z","branch":"p1","head":"A2","model":"gamma","finding_id":"g-2","severity":"sug","file":"f","line":2,"verdict":"fixed","pr":101,"thread_id":"T2"}'
  echo '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"p2","head":"B1","model":"gamma","finding_id":"g-3","severity":"sug","file":"f","line":3,"verdict":"fixed","pr":102,"thread_id":"T3"}'
} > "$LP"
gamma_win() { printf '%s\n' "$1" | awk '/Last-/{f=1} f && $1=="gamma"{print $2; exit}'; }
pr_out="$(CR_LEDGER="$LP" bash "$CS" --window 2 2>&1)"; pr_rc=$?
check "window of 2 PRs: cr-scores exits 0" "$pr_rc" "0"
check "window of 2 PRs counts all 3 findings across 3 heads" "$(gamma_win "$pr_out")" "3"
contains "header says the window unit is PR" "$pr_out" "window unit: PR"
pr1_out="$(CR_LEDGER="$LP" bash "$CS" --window 1 2>&1)"; pr1_rc=$?
check "window of 1 PR: cr-scores exits 0" "$pr1_rc" "0"
check "window of 1 PR counts only the newest PR's finding" "$(gamma_win "$pr1_out")" "1"
echo '{"kind":"finding","ts":"2026-10-01T00:30:00Z","branch":"p1","head":"A2","model":"gamma","finding_id":"g-4","severity":"sug","file":"f","line":4,"verdict":"agreed"}' >> "$LP"
pr4_out="$(CR_LEDGER="$LP" bash "$CS" --window 2 2>&1)"; pr4_rc=$?
check "no-pr row on a known head: cr-scores exits 0" "$pr4_rc" "0"
check "a no-pr row on a known head follows its PR into the window" "$(gamma_win "$pr4_out")" "4"
head_out="$(CR_LEDGER="$L" bash "$CS" --window 2 2>&1)"; head_rc=$?
check "head fallback: cr-scores exits 0" "$head_rc" "0"
contains "header says head fallback when no row carries a pr" "$head_out" "window unit: head"

LF2="$tmp/pr-filter.jsonl"
{
  echo '{"kind":"finding","ts":"2026-10-01T00:00:00Z","branch":"p1","head":"A1","model":"gamma","finding_id":"r-1","severity":"sug","file":"f","line":1,"verdict":"fixed","pr":101,"perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-10-01T01:00:00Z","branch":"p1","head":"A2","model":"gamma","finding_id":"r-2","severity":"sug","file":"f","line":2,"verdict":"fixed","pr":101,"perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-10-01T00:10:00Z","branch":"p1","head":"A1","model":"gamma","finding_id":"o-1","severity":"sug","file":"f","line":3,"verdict":"fixed","perspective":"on"}'
  echo '{"kind":"finding","ts":"2026-10-01T01:10:00Z","branch":"p1","head":"A2","model":"gamma","finding_id":"o-2","severity":"sug","file":"f","line":4,"verdict":"fixed","perspective":"on"}'
  echo '{"kind":"finding","ts":"2026-10-02T00:10:00Z","branch":"p2","head":"B1","model":"gamma","finding_id":"o-3","severity":"sug","file":"f","line":5,"verdict":"fixed","perspective":"on","pr":102}'
} > "$LF2"
flt_out="$(CR_LEDGER="$LF2" bash "$CS" --perspective on --window 2 2>&1)"; flt_rc=$?
check "perspective filter: cr-scores exits 0" "$flt_rc" "0"
check "a perspective filter keeps the PR mapping, so two heads of one PR are one window unit" "$(gamma_win "$flt_out")" "3"

LB="$tmp/pr-reused-branch.jsonl"
{
  echo '{"kind":"finding","ts":"2026-10-01T00:00:00Z","branch":"p3","head":"C1","model":"gamma","finding_id":"b-1","severity":"sug","file":"f","line":1,"verdict":"fixed","pr":201}'
  echo '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"p3","head":"C3","model":"gamma","finding_id":"b-2","severity":"sug","file":"f","line":2,"verdict":"fixed"}'
  echo '{"kind":"finding","ts":"2026-10-03T00:00:00Z","branch":"p3","head":"C2","model":"gamma","finding_id":"b-3","severity":"sug","file":"f","line":3,"verdict":"fixed","pr":202}'
} > "$LB"
reuse_out="$(CR_LEDGER="$LB" bash "$CS" --window 2 2>&1)"; reuse_rc=$?
check "reused branch: cr-scores exits 0" "$reuse_rc" "0"
check "a reused branch does not pull a no-pr row into the last PR's window unit" "$(gamma_win "$reuse_out")" "2"

LO="$tmp/pr-proto-branch.jsonl"
{
  echo '{"kind":"finding","ts":"2026-10-01T00:00:00Z","branch":"constructor","head":"D1","model":"gamma","finding_id":"c-1","severity":"sug","file":"f","line":1,"verdict":"fixed","pr":301}'
  echo '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"__proto__","head":"D2","model":"gamma","finding_id":"c-2","severity":"sug","file":"f","line":2,"verdict":"fixed","pr":302}'
  echo '{"kind":"finding","ts":"2026-10-03T00:00:00Z","branch":"toString","head":"D3","model":"gamma","finding_id":"c-3","severity":"sug","file":"f","line":3,"verdict":"fixed"}'
} > "$LO"
proto_out="$(CR_LEDGER="$LO" bash "$CS" --window 3 2>&1)"; proto_rc=$?
check "prototype-named branches: cr-scores exits 0" "$proto_rc" "0"
check "prototype-named branches count as three window units" "$(gamma_win "$proto_out")" "3"

gen() { python3 -I -c 'import json,sys,datetime
out,slug,rm,n,verdict,prs,days,how,tag=sys.argv[1:10]
n,prs=int(n),int(prs)
ts=(datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=float(days))).strftime("%Y-%m-%dT%H:%M:%SZ")
with open(out,"a") as fh:
    w=lambda r: fh.write(json.dumps(r)+"\n")
    for p in range(prs):
        b="%s-%s-p%d"%(tag,slug,p)
        if rm!="-": w({"kind":"attempt","ts":ts,"branch":b,"head":"H"+b,"model":slug,"status":"ok","artifact":"diff","responding_model":rm})
    for i in range(n):
        b="%s-%s-p%d"%(tag,slug,i%prs); fid="%s-%s-%d"%(slug,verdict,i)
        row={"kind":"finding","ts":ts,"branch":b,"head":"H"+b,"model":slug,"finding_id":fid,"severity":"imp","file":"f","line":i,"verdict":verdict if how=="raw" else "","artifact":"diff","perspective":"off"}
        w(row)
        if how=="amend": w({"kind":"amend","ts":ts,"branch":b,"target_head":"H"+b,"finding_id":fid,"artifact":"diff","perspective":"off","set":{"verdict":verdict},"reason":"r"})
' "$@"; }
advice_for() { printf '%s\n' "$1" | awk -v k="$2" '/^=== Advice/{f=1; next} /^===/{f=0} f && $1==k {print; exit}'; }
recorded_diff_field() { python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
r=[x for x in d["rows"] if (x["slug"],x["responding_model"],x["scope"],x["verdict_source"])==(sys.argv[2],sys.argv[3],"diff","recorded-disposition")]
v=r[0].get(sys.argv[4]) if r else "NO-ROW"
print(json.dumps(v) if isinstance(v,(dict,list,bool)) or v is None else v)' "$@"; }

LQ1="$tmp/q-deferred.jsonl"; gen "$LQ1" codex gpt-t 40 deferred 12 2 amend q1
q1_out="$(CR_LEDGER="$LQ1" bash "$CS" 2>&1)"
not_contains "all_deferred_insufficient: no drop advice" "$q1_out" "consider dropping"
contains "all_deferred_insufficient: insufficient evidence" "$(advice_for "$q1_out" codex:gpt-t)" "insufficient evidence"
CR_LEDGER="$LQ1" bash "$CS" --json > "$tmp/q1.json" 2>/dev/null
check "all_deferred_insufficient: no author_agreement" "$(recorded_diff_field "$tmp/q1.json" codex gpt-t author_agreement)" "null"

LQ2="$tmp/q-onepr.jsonl"; gen "$LQ2" codex gpt-r 40 disproved 1 2 amend q2
q2_out="$(CR_LEDGER="$LQ2" bash "$CS" 2>&1)"
not_contains "repeated_same_pr_low_evidence: no drop advice" "$q2_out" "consider dropping"
contains "repeated_same_pr_low_evidence: insufficient evidence" "$(advice_for "$q2_out" codex:gpt-r)" "insufficient evidence"
LQ2b="$tmp/q-onepr-deferred.jsonl"; gen "$LQ2b" codex gpt-s 40 disproved 1 2 amend q2b; gen "$LQ2b" codex gpt-s 9 deferred 9 2 amend q2c
q2b_out="$(CR_LEDGER="$LQ2b" bash "$CS" 2>&1)"
contains "repeated_same_pr_low_evidence: deferred-only PRs do not count" "$(advice_for "$q2b_out" codex:gpt-s)" "insufficient evidence (40 decided over 1 PR(s)"
LQ2d="$tmp/q-few-decided.jsonl"; gen "$LQ2d" codex gpt-n 20 disproved 12 2 amend q2d
q2d_out="$(CR_LEDGER="$LQ2d" bash "$CS" 2>&1)"
contains "thin_decided_insufficient: 20 decided over 12 PRs is thin" "$(advice_for "$q2d_out" codex:gpt-n)" "insufficient evidence (20 decided over 12 PR(s)"
not_contains "thin_decided_insufficient: never low-agreement advice" "$q2d_out" "low author agreement"
LQ2k="$tmp/q-threshold.jsonl"; gen "$LQ2k" codex gpt-k 30 agreed 10 2 amend q2k; gen "$LQ2k" codex gpt-k 10 disproved 10 2 amend q2k
contains "drop_below_wiring: 75% passes the default 40% threshold" "$(CR_LEDGER="$LQ2k" bash "$CS" 2>&1 | awk '/^=== Advice/{f=1} f && $1=="codex:gpt-k"')" "ok (author agreement 75.0%"
contains "drop_below_wiring: CR_SCORES_DROP_BELOW=80 makes 75% investigate" "$(CR_LEDGER="$LQ2k" CR_SCORES_DROP_BELOW=80 bash "$CS" 2>&1 | awk '/^=== Advice/{f=1} f && $1=="codex:gpt-k"')" "low author agreement; investigate (75.0%"

LQ3="$tmp/q-bookkeeping.jsonl"; gen "$LQ3" coverage-deferral - 40 disproved 12 2 amend q3
q3_out="$(CR_LEDGER="$LQ3" bash "$CS" 2>&1)"
not_contains "bookkeeping_no_drop: no drop advice" "$q3_out" "consider dropping"
not_contains "bookkeeping_no_drop: no low-agreement advice" "$q3_out" "low author agreement"
contains "bookkeeping_no_drop: named as not a reviewer" "$(advice_for "$q3_out" not)" "not a reviewer (bookkeeping or unmapped slug), no reviewer advice: coverage-deferral:unknown"
CR_LEDGER="$LQ3" bash "$CS" --json > "$tmp/q3.json" 2>/dev/null
check "bookkeeping_no_drop: JSON advice says not-a-reviewer" "$(python3 -I -c 'import json,sys
print([a["advice"] for a in json.load(open(sys.argv[1]))["advice"]])' "$tmp/q3.json")" "['not-a-reviewer']"

LQ4="$tmp/q-window.jsonl"; gen "$LQ4" codex gpt-w 80 disproved 12 60 amend q4old; gen "$LQ4" codex gpt-w 40 agreed 12 2 amend q4new
q4_out="$(CR_LEDGER="$LQ4" bash "$CS" 2>&1)"
not_contains "advice_uses_window: no all-time drop advice" "$q4_out" "consider dropping"
contains "advice_uses_window: the default window is the trailing 14 days" "$q4_out" "trailing 14 days"
contains "advice_uses_window: ok in the default window" "$(advice_for "$q4_out" codex:gpt-w)" "ok"
since90="$(python3 -I -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=90)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
q4w_out="$(CR_LEDGER="$LQ4" bash "$CS" --since "$since90" 2>&1)"
contains "advice_uses_window: the explicit window is named" "$q4w_out" "$since90"
contains "advice_uses_window: investigate in the explicit window" "$(advice_for "$q4w_out" codex:gpt-w)" "low author agreement; investigate"
until30="$(python3 -I -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=30)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
CR_LEDGER="$LQ4" bash "$CS" --since "$since90" --until "$until30" --json > "$tmp/q4u.json" 2>/dev/null
check "--until cuts the quality view" "$(recorded_diff_field "$tmp/q4u.json" codex gpt-w agreed) $(recorded_diff_field "$tmp/q4u.json" codex gpt-w disproved)" "0 80"
LQ4u="$tmp/q-until.jsonl"; gen "$LQ4u" codex gpt-u 40 agreed 12 35 amend q4u
CR_LEDGER="$LQ4u" bash "$CS" --until "$until30" --json > "$tmp/q4ua.json" 2>/dev/null
check "until_alone_window: --until alone reads the 14 days before it" "$(recorded_diff_field "$tmp/q4ua.json" codex gpt-u agreed)" "40"
since10="$(python3 -I -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=10)).strftime("%Y-%m-%dT%H:%M:%SZ"))')"
CR_LEDGER="$LQ4u" bash "$CS" --since "$since10" --until "$until30" >/dev/null 2>&1; check "until_alone_window: --since after --until exits 2" "$?" "2"

LQ5="$tmp/q-defer.jsonl"; gen "$LQ5" codex gpt-d 30 agreed 10 2 amend q5; gen "$LQ5" codex gpt-d 10 deferred 10 2 amend q5
q5_out="$(CR_LEDGER="$LQ5" bash "$CS" 2>&1)"
CR_LEDGER="$LQ5" bash "$CS" --json > "$tmp/q5.json" 2>/dev/null
check "deferrals_visible: JSON deferred" "$(recorded_diff_field "$tmp/q5.json" codex gpt-d deferred)" "10"
check "deferrals_visible: coverage leaves deferred out of decided" "$(recorded_diff_field "$tmp/q5.json" codex gpt-d adjudication_coverage)" "0.75"
check "deferrals_visible: agreement ignores deferred" "$(recorded_diff_field "$tmp/q5.json" codex gpt-d author_agreement)" "1.0"
contains "deferrals_visible: the text names the deferred count" "$q5_out" "10 deferred"

LQ6="$tmp/q-mixed.jsonl"; cat "$LQ5" "$LQ2" "$LQ3" > "$LQ6"; gen "$LQ6" codex - 3 agreed 1 1 raw q6
q6_txt="$(CR_LEDGER="$LQ6" bash "$CS" 2>&1)"
CR_LEDGER="$LQ6" bash "$CS" --json > "$tmp/q6.json" 2>/dev/null; q6_rc=$?
check "--json exits 0" "$q6_rc" "0"
q6_cmp="$(printf '%s\n' "$q6_txt" | python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1])); text={}; on=False
for l in sys.stdin:
    if l.startswith("=== Quality view"): on=True; continue
    if l.startswith("==="): on=False
    c=l.split()
    if on and len(c)>=10 and ":" in c[0] and c[4].isdigit(): text[(c[0],c[1],c[2])]=c[3:9]
want={("%s:%s"%(r["slug"],r["responding_model"]),r["scope"],r["verdict_source"]):[str(r[k]) for k in ("total","agreed","disproved","deferred","unresolved","prs")] for r in d["rows"]}
print("match" if want and text==want else "text=%r json=%r"%(text,want))' "$tmp/q6.json")"
check "JSON_counts_match_text: text and JSON agree row for row" "$q6_cmp" "match"

LQ7="$tmp/q-gating.jsonl"; gen "$LQ7" codex gpt-g 4 agreed 4 2 raw q7
python3 -I -c 'import json,sys
rows=[json.loads(l) for l in open(sys.argv[1])]
base=[r for r in rows if r["kind"]=="finding"][0]
with open(sys.argv[1],"a") as fh:
    for i,sev in enumerate(["Suggestion","sug","minor"]):
        fh.write(json.dumps(dict(base,finding_id="sug-%d"%i,severity=sev,line=100+i,verdict="agreed"))+"\n")' "$LQ7"
CR_LEDGER="$LQ7" bash "$CS" --json > "$tmp/q7-all.json" 2>/dev/null
CR_LEDGER="$LQ7" bash "$CS" --json --gating > "$tmp/q7-gating.json" 2>/dev/null; q7_rc=$?
check "gating_filter: exit 0" "$q7_rc" "0"
check "gating_filter: without the flag every finding counts" "$(recorded_diff_field "$tmp/q7-all.json" codex gpt-g total)" "7"
check "gating_filter: with the flag only critical and important count" "$(recorded_diff_field "$tmp/q7-gating.json" codex gpt-g total)" "4"

CR_LEDGER="$LQ6" bash "$CS" --since not-a-date >/dev/null 2>&1; check "--since not a date: exit 2" "$?" "2"
CR_LEDGER="$LQ6" bash "$CS" --until not-a-date >/dev/null 2>&1; check "--until not a date: exit 2" "$?" "2"
CR_LEDGER="$LQ6" bash "$CS" --since >/dev/null 2>&1; check "--since without a value: exit 2" "$?" "2"
CR_LEDGER="$LQ6" bash "$CS" --by-branch --json >/dev/null 2>&1; check "--json with --by-branch: exit 2" "$?" "2"
q7_out="$(CR_LEDGER="$LQ6" bash "$CS" --window 3 --artifact diff --perspective off 2>&1)"; q7_rc=$?
check "existing flags with the quality view: exit 0" "$q7_rc" "0"
contains "existing flags: the window table stays" "$q7_out" "Last-3-PRs"
contains "accept_yield_not_precision: the yield is labelled not precision" "$q7_out" "acceptance_yield = agreed / all findings, not precision"

LI="$tmp/in-increment.jsonl"
inc_now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
inc_find() { printf '{"kind":"finding","ts":"'"$inc_now"'","branch":"b","head":"%s","model":"%s","finding_id":"%s","severity":"imp","file":"f","line":1,"verdict":""}\n' "$@"; }
inc_stamp() { printf '{"kind":"amend","ts":"'"$inc_now"'","branch":"b","target_head":"%s","finding_id":"%s","set":{"increment":"%s"},"reason":"r"}\n' "$@"; }
{
  printf '{"kind":"round-scope","ts":"2026-12-01T00:00:00Z","branch":"b","head":"I1","round":1,"scope":"full","source":"panel-first-pass","status":"ok"}\n'
  printf '{"kind":"round-scope","ts":"2026-12-01T00:00:00Z","branch":"b","head":"I2","round":2,"scope":"increment","source":"panel-first-pass","status":"ok"}\n'
  inc_find I1 alpha i-1; inc_stamp I1 i-1 in
  inc_find I2 alpha i-2; inc_stamp I2 i-2 in
  inc_find I2 alpha i-3; inc_stamp I2 i-3 in
  inc_find I2 alpha i-4; inc_stamp I2 i-4 outside-delta
  inc_find I2 alpha i-5
  inc_find I1 beta j-1; inc_stamp I1 j-1 in
  inc_find I2 beta j-2
} > "$LI"
ins_out="$(CR_LEDGER="$LI" bash "$CS" 2>&1)"
check "INS1 3 stamped round-2 rows, 2 of them in, give 67% (3)" "$(printf '%s\n' "$ins_out" | awk '$1=="alpha"{print $(NF-1), $NF; exit}')" "67% (3)"
check "INS2 round-1 and unstamped rows are not counted; n=0 shows -" "$(printf '%s\n' "$ins_out" | awk '$1=="beta"{print $NF; exit}')" "-"
contains "INS1 the column is headed in_inc% (n)" "$ins_out" "in_inc% (n)"
CR_LEDGER="$LI" bash "$CS" --json > "$tmp/ins.json" 2>/dev/null
check "INS3 --json carries in_increment_share and in_increment_n" "$(python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(sorted((r["slug"], r["in_increment_n"], r["in_increment_share"]) for r in d["rows"]))' "$tmp/ins.json")" "[('alpha', 3, 0.6667), ('beta', 0, None)]"
LI2="$tmp/in-increment-old.jsonl"
{
  cat "$LI"
  printf '{"kind":"round-scope","ts":"2020-01-01T00:00:00Z","branch":"b","head":"I0","round":2,"scope":"increment","source":"panel-first-pass","status":"ok"}\n'
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"I0","model":"alpha","finding_id":"old-1","severity":"imp","file":"f","line":1,"verdict":""}\n'
  printf '{"kind":"amend","ts":"2020-01-01T00:00:01Z","branch":"b","target_head":"I0","finding_id":"old-1","set":{"increment":"outside-delta"},"reason":"r"}\n'
} > "$LI2"
CR_LEDGER="$LI2" bash "$CS" --json > "$tmp/ins2.json" 2>/dev/null
check "INS3 --json counts only the rows inside the quality-view window" "$(python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(sorted((r["slug"], r["in_increment_n"], r["in_increment_share"]) for r in d["rows"]))' "$tmp/ins2.json")" "[('alpha', 3, 0.6667), ('beta', 0, None)]"
CR_LEDGER="$LI2" bash "$CS" --json --since 2019-01-01T00:00:00Z > "$tmp/ins3.json" 2>/dev/null
check "INS3 an explicit --since widens the count with the quality view" "$(python3 -I -c 'import json,sys
d=json.load(open(sys.argv[1]))
print(sorted((r["slug"], r["in_increment_n"]) for r in d["rows"]))' "$tmp/ins3.json")" "[('alpha', 4), ('beta', 0)]"

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
GH="$tmp/sg-home"; mkdir -p "$GH/.config/himmel"; printf '%064d\n' 1 > "$GH/.config/himmel/go-hmac.key"
LA="$HERE/ledger-append.sh"
sg_la() { HOME="$GH" CR_LEDGER="$SG_L" bash "$LA" "$@" >/dev/null 2>&1; }
sg_fix() {
  SG_DIR="$tmp/sg-$1"; SG_L="$SG_DIR.jsonl"; mkdir -p "$SG_DIR"
  ( cd "$SG_DIR" && git init -q && git config user.email t@t.test && git config user.name tester && git config commit.gpgsign false \
    && seq 1 60 | sed 's/^/l/' > a.sh && printf 'x\n' > b.sh && git add a.sh b.sh && git commit -q -m R \
    && sed "$2s/.*/changed/" a.sh > a.new && mv a.new a.sh && git commit -q -am N ) || return 1
  SG_R="$(git -C "$SG_DIR" rev-parse HEAD~1)"; SG_N="$(git -C "$SG_DIR" rev-parse HEAD)"
  ( cd "$SG_DIR" \
    && sg_la finding --branch fb --head "$SG_R" --model codex --id sug-1 --severity sug --file a.sh --line 10 \
    && sg_la avail --branch fb --head "$SG_R" --model codex --status ok \
    && sg_la avail --branch fb --head "$SG_N" --model codex --status ok )
}
sg_run() { ( cd "$SG_DIR" && HOME="$GH" CR_LEDGER="$SG_L" bash "$CS" --suggestion-touch "$@" 2>&1 ); }

sg_fix one 11 || echo "FAIL - SG fixture one did not build"
check "SG1 a Suggestion at a.sh:10 with line 11 changed is touched" "$(sg_run)" "suggestion-touch: 1/1 (100%), unknown 0; touched-beside-fix 0; window ±3
sug-fixed 0"
check "SG6 --until before the row leaves nothing to measure" "$(sg_run --until 2020-01-01T00:00:00Z | head -1)" "suggestion-touch: 0/0 (-), unknown 0; touched-beside-fix 0; window ±3"
check "SG6 --artifact doc leaves nothing to measure" "$(sg_run --artifact doc | head -1)" "suggestion-touch: 0/0 (-), unknown 0; touched-beside-fix 0; window ±3"
check "SG6 --perspective on leaves nothing to measure" "$(sg_run --perspective on | head -1)" "suggestion-touch: 0/0 (-), unknown 0; touched-beside-fix 0; window ±3"
sg_fix far 40 || echo "FAIL - SG fixture far did not build"
check "SG2 a change at line 40 is not touched" "$(sg_run | head -1)" "suggestion-touch: 0/1 (0%), unknown 0; touched-beside-fix 0; window ±3"

SG3_L="$tmp/sg3.jsonl"
{
  printf '{"kind":"finding","ts":"2026-12-01T00:00:00Z","branch":"fb","head":"0000000000000000000000000000000000000001","model":"codex","finding_id":"sug-1","severity":"sug","file":"a.sh","line":10,"verdict":""}\n'
  printf '{"kind":"avail","ts":"2026-12-01T00:00:00Z","branch":"fb","head":"0000000000000000000000000000000000000001","model":"codex","status":"ok"}\n'
  printf '{"kind":"avail","ts":"2026-12-01T00:00:01Z","branch":"fb","head":"0000000000000000000000000000000000000002","model":"codex","status":"ok"}\n'
} > "$SG3_L"
check "SG3 a head git cannot resolve is unknown, not in n" "$( cd "$SG_DIR" && HOME="$GH" CR_LEDGER="$SG3_L" bash "$CS" --suggestion-touch 2>&1 | head -1 )" "suggestion-touch: 0/0 (-), unknown 1; touched-beside-fix 0; window ±3"
check "SG6 --until compares instants, not text: a +02:00 cutoff before the row excludes it" "$( cd "$SG_DIR" && HOME="$GH" CR_LEDGER="$SG3_L" bash "$CS" --suggestion-touch --until 2026-12-01T01:00:00+02:00 2>&1 | head -1 )" "suggestion-touch: 0/0 (-), unknown 0; touched-beside-fix 0; window ±3"
( cd "$SG_DIR" && HOME="$GH" CR_LEDGER="$SG3_L" bash "$CS" --suggestion-touch --since not-a-date >/dev/null 2>&1 ); check "SG6 --since not a date exits 2" "$?" "2"

sg_fix beside 11 || echo "FAIL - SG fixture beside did not build"
( cd "$SG_DIR" && sg_la finding --branch fb --head "$SG_R" --model codex --id imp-1 --severity imp --file a.sh --line 30 \
  && sg_la amend --branch fb --head "$SG_R" --id imp-1 --set verdict=fixed --reason "SG4 fixture" )
check "SG4 a qualifying signed imp row on a.sh leaves 1/1 and counts touched-beside-fix 1" "$(sg_run | head -1)" "suggestion-touch: 1/1 (100%), unknown 0; touched-beside-fix 1; window ±3"
sg_fix fresh 11 || echo "FAIL - SG fixture fresh did not build"
( cd "$SG_DIR" && sg_la finding --branch fb --head "$SG_R" --model codex --id imp-2 --severity imp --file a.sh --line 30 --verdict fixed )
check "SG4 the fresh imp row is in the ledger, so the negative control is not vacuous" "$(grep -c '"finding_id":"imp-2"' "$SG_L")" "1"
check "SG4 a fresh imp finding carrying fixed opens nothing: touched-beside-fix 0" "$(sg_run | head -1)" "suggestion-touch: 1/1 (100%), unknown 0; touched-beside-fix 0; window ±3"

sg_fix other 11 || echo "FAIL - SG fixture other did not build"
( cd "$SG_DIR" && sg_la finding --branch fb --head "$SG_R" --model codex --id imp-3 --severity imp --file b.sh --line 1 \
  && sg_la amend --branch fb --head "$SG_R" --id imp-3 --set verdict=fixed --reason "SG5 fixture" )
check "SG5 a qualifying imp row on b.sh still counts: the exception is head-scoped" "$(sg_run)" "suggestion-touch: 1/1 (100%), unknown 0; touched-beside-fix 1; window ±3
sug-fixed 0"
( cd "$SG_DIR" && sg_la amend --branch fb --head "$SG_R" --id sug-1 --set verdict=fixed --reason "SG5 fixture" )
check "SG5 amending the sug row fixed gives sug-fixed 1" "$(sg_run | tail -1)" "sug-fixed 1"

if command -v zstd >/dev/null 2>&1; then
  ARCH_DIR="$tmp/arch-scores"; mkdir -p "$ARCH_DIR"
  ARCH_L="$ARCH_DIR/cr-critic-scores.jsonl"
  ARCH_DUP='{"kind":"avail","ts":"2026-12-01T10:00:00Z","branch":"b-arch","head":"arch1111","model":"arch-model","status":"ok","responding_model":"arch-v1"}'
  {
    printf '%s\n' "$ARCH_DUP"
    printf '{"kind":"finding","ts":"2026-12-01T10:00:01Z","branch":"b-arch","head":"arch1111","model":"arch-model","finding_id":"arch-1","severity":"imp","file":"scripts/a.sh","line":1,"verdict":""}\n'
    printf '{"kind":"amend","ts":"2026-12-01T10:00:02Z","branch":"b-arch","target_head":"arch1111","finding_id":"arch-1","set":{"verdict":"agreed"},"reason":"ok"}\n'
  } | zstd -cq > "$ARCH_DIR/cr-critic-scores.2026-12-10.jsonl.zst"
  {
    printf '%s\n' "$ARCH_DUP"
    printf '{"kind":"avail","ts":"2026-12-12T10:00:00Z","branch":"b-live","head":"live2222","model":"live-model","status":"ok","responding_model":"live-v1"}\n'
    printf '{"kind":"finding","ts":"2026-12-12T10:00:01Z","branch":"b-live","head":"live2222","model":"live-model","finding_id":"live-1","severity":"imp","file":"scripts/b.sh","line":2,"verdict":""}\n'
    printf '{"kind":"amend","ts":"2026-12-12T10:00:02Z","branch":"b-live","target_head":"live2222","finding_id":"live-1","set":{"verdict":"disproved"},"reason":"no"}\n'
  } > "$ARCH_L"
  arch_out="$(CR_LEDGER="$ARCH_L" bash "$CS" --since 2026-11-01T00:00:00Z 2>&1)"
  check "ARCH1 default scorecard shows the archived finding of arch-model in both history tables" "$(grep -c -E '^arch-model +1 +100% ' <<< "$arch_out")" "2"
  arch_json="$(CR_LEDGER="$ARCH_L" bash "$CS" --json --since 2026-11-01T00:00:00Z 2>/dev/null)"
  check "ARCH2 --json includes archived finding with deduplicated count" "$(python3 -I -c 'import json,sys
d=json.loads(sys.argv[1])
print(sorted((r["slug"], r["total"], r["agreed"], r["disproved"]) for r in d["rows"]))' "$arch_json")" "[('arch-model', 1, 1, 0), ('live-model', 1, 0, 1)]"
  arch_bb="$(CR_LEDGER="$ARCH_L" bash "$CS" --by-branch 2>&1)"
  arch_b_arch="$(awk '/^b-arch /{f=1; next} f{print; exit}' <<< "$arch_bb")"
  arch_b_live="$(awk '/^b-live /{f=1; next} f{print; exit}' <<< "$arch_bb")"
  check "ARCH3 --by-branch sees b-arch and b-live each with 1 deduplicated call and 1 finding" "$(grep -c -F -- '-> 1 round(s), 1 critic call(s), 1 finding(s) recorded' <<< "$arch_b_arch")|$(grep -c -F -- '-> 1 round(s), 1 critic call(s), 1 finding(s) recorded' <<< "$arch_b_live")" "1|1"
  rm -f "$ARCH_L"
  arch_only="$(CR_LEDGER="$ARCH_L" bash "$CS" --json --since 2026-11-01T00:00:00Z 2>/dev/null)"
  check "ARCH4 archive-only directory (missing live jsonl) still returns archived rows" "$(python3 -I -c 'import json,sys
d=json.loads(sys.argv[1])
print([(r["slug"], r["total"]) for r in d["rows"]])' "$arch_only")" "[('arch-model', 1)]"
  mkdir -p "$tmp/sym-real/sub/dir" "$tmp/sym-real/sub/store"
  cp "$ARCH_DIR/cr-critic-scores.2026-12-10.jsonl.zst" "$tmp/sym-real/sub/store/"
  ln -s "$tmp/sym-real/sub/dir" "$tmp/sym-dir-link"
  ln -s "sym-dir-link/../store/cr-critic-scores.jsonl" "$tmp/hop1.jsonl"
  arch_sym="$(CR_LEDGER="$tmp/hop1.jsonl" bash "$CS" --json --since 2026-11-01T00:00:00Z 2>/dev/null)"
  check "ARCH6 dangling symlink traversing symlinked dir before .. resolves sibling archives" "$(python3 -I -c 'import json,sys
d=json.loads(sys.argv[1])
print([(r["slug"], r["total"]) for r in d["rows"]])' "$arch_sym")" "[('arch-model', 1)]"
  if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$tmp/no-list-dir"
    chmod 000 "$tmp/no-list-dir"
    CR_LEDGER="$tmp/no-list-dir/cr-critic-scores.jsonl" bash "$CS" --json >/dev/null 2>&1; arch_perm_rc=$?
    chmod 755 "$tmp/no-list-dir"
    check "ARCH7 unreadable ledger directory fails closed with exit 2" "$arch_perm_rc" "2"
  fi
  mkdir -p "$tmp/empty-arch"
  : | zstd -cq > "$tmp/empty-arch/cr-critic-scores.2026-12-10.jsonl.zst"; zrc=$?
  check "ARCH8 fixture empty .jsonl.zst created cleanly" "$zrc" "0"
  CR_LEDGER="$tmp/empty-arch/cr-critic-scores.jsonl" bash "$CS" --json >/dev/null 2>&1; arch_empty_rc=$?
  check "ARCH8 empty .jsonl.zst archive fails closed with exit 2" "$arch_empty_rc" "2"
  printf 'not-valid-zstd' > "$ARCH_DIR/cr-critic-scores.2026-12-11.jsonl.zst"
  CR_LEDGER="$ARCH_L" bash "$CS" --json >/dev/null 2>&1; arch_bad_rc=$?
  check "ARCH5 corrupt .jsonl.zst archive fails closed with exit 2" "$arch_bad_rc" "2"
fi

place() { CR_LEDGER="$L" bash "$@" 2>&1; echo "rc=$?"; }
check "the old place prints the same scorecard" "$(place "$HERE/cr-scores.sh")" "$(place "$CS")"
contains "the old place prints a scorecard" "$(place "$HERE/cr-scores.sh")" "alpha"
check "the old place refuses an unknown option" "$(place "$HERE/cr-scores.sh" --bogus)" $'cr-scores.sh: unknown option --bogus\nrc=2'

git init -q "$tmp/here" && git init -q "$tmp/other" || exit 1
cp "$L" "$tmp/here/.git/cr-critic-scores.jsonl" && sed 's/alpha/elsewhere/g' "$L" > "$tmp/other/.git/cr-critic-scores.jsonl" || exit 1
for at in "$HERE/cr-scores.sh" "$CS"; do
  git_dir_out="$(cd "$tmp/here" && env -u CR_LEDGER GIT_DIR="$tmp/other/.git" bash "$at" 2>&1)"
  contains "a set GIT_DIR does not pick the ledger: ${at#"$REPO"/} reads the one it stands in" "$git_dir_out" "alpha"
  not_contains "${at#"$REPO"/} does not read the ledger of GIT_DIR" "$git_dir_out" "elsewhere"
done

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
