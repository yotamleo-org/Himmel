#!/usr/bin/env bash
# scripts/cr/test-cr-round-metrics.sh — fixture ledger with KNOWN numbers for
# cr-round-metrics.sh. bash 3.2-safe.
# shellcheck disable=SC2015,SC2016  # A && B || C intentional; literal $var in fixture text
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"; CM="$HERE/cr-round-metrics.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/cr-round-metrics.XXXXXX")" || exit 1; trap 'rm -rf "$tmp"' EXIT
L="$tmp/ledger.jsonl"; K="$tmp/known.json"
fails=0
check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

f() {
  printf '{"kind":"finding","ts":"%s","branch":"%s","head":"%s","model":"codex","finding_id":"%s","severity":"%s","round":%s,"file":"x.sh","line":1,"verdict":"","text":"%s"}\n' "$1" "$2" "$3" "$5" "$6" "$4" "$7"
}
{
  f 2026-07-01T00:00:00Z fix/old o1 1 c-1 imp 'NUL-delimited paths are split on newline'
  f 2026-10-01T00:00:00Z fix/a a1 1 c-1 imp 'unquoted $var causes word splitting in the guard'
  f 2026-10-01T00:00:01Z fix/a a1 1 c-2 sug 'rm -rf cleanup on an unvalidated path'
  f 2026-10-01T01:00:00Z fix/a a2 2 c-3 imp 'NUL-delimited paths are split on newline again'
  f 2026-10-01T02:00:00Z fix/a a3 3 c-4 sug 'unquoted $var causes word splitting again'
  f 2026-10-05T00:00:00Z fix/b b1 1 c-1 imp 'unquoted $var in the tokenizer breaks word splitting'
  f 2026-10-05T01:00:00Z fix/b b2 2 c-2 imp 'no timeout bound on the loop; it hangs'
  f 2026-10-05T02:00:00Z fix/b b3 3 c-3 crit 'fail-open on parse error lets the command through'
  f 2026-10-05T03:00:00Z fix/b b4 4 c-4 crit 'this test is vacuous: the assertion cannot fail'
  echo '{"kind":"amend","ts":"2026-10-01T00:05:00Z","branch":"","target_head":"a1","finding_id":"c-2","artifact":"diff","perspective":"off","set":{"verdict":"disproved"}}'
  echo '{"kind":"avail","ts":"2026-10-01T00:00:00Z","branch":"fix/a","head":"a1","model":"codex","status":"ok"}'
} > "$L"
cat > "$K" <<'EOF'
{"classes":[{"id":"timeout-bound","kind":"fix","learning_match":"timeout|hangs"}]}
EOF

out="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --days 30 --known "$K" 2>&1)"
rc=$?
check "exit 0" "$rc" "0"
json="$(grep -m1 '^{' <<< "$out")"
q() { node -e 'let o=JSON.parse(process.argv[1]),v=o;for(const k of process.argv[2].split("."))v=v==null?v:v[k];console.log(v===undefined?"undef":typeof v==="object"?JSON.stringify(v):v)' "$json" "$1" 2>&1; }

check "branches in window" "$(q branches)" "2"
check "rounds p50" "$(q rounds.p50)" "3"
check "rounds p90" "$(q rounds.p90)" "4"
check "cap hits" "$(q cap_hits.count)" "1"
check "cap hit branch" "$(q cap_hits.branches)" '["fix/b"]'
check "findings total" "$(q findings.total)" "8"
check "severity crit" "$(q findings.by_severity.crit)" "2"
check "severity imp" "$(q findings.by_severity.imp)" "4"
check "severity sug" "$(q findings.by_severity.sug)" "2"
check "class quoting" "$(q findings.by_class.quoting-tokenization)" "3"
check "class nul" "$(q findings.by_class.nul-delimited)" "1"
check "verdict disproved" "$(q findings.by_verdict.disproved)" "1"
check "repeat count" "$(q repeat.vs_earlier_prs.count)" "2"
check "repeat rate" "$(q repeat.vs_earlier_prs.rate)" "0.25"
check "known matched" "$(q repeat.known_findings.matched)" "1"
check "top class" "$(node -e 'console.log(JSON.parse(process.argv[1]).top_classes[0].class)' "$json")" "quoting-tokenization"
check "summary line" "$(grep -c '^cr-round-metrics: ' <<< "$out")" "1"

printf 'fix/a\tgated\n' > "$tmp/groups.tsv"
json="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --groups "$tmp/groups.tsv" | grep -m1 '^{')"
check "group gated p90" "$(q groups.gated.p90)" "3"
check "group ungrouped cap hits" "$(q groups.ungrouped.cap_hits)" "1"
check "group gated repeat rate" "$(q groups.gated.repeat_rate)" "0.25"

json="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-05T01:30:00Z --known "$K" | grep -m1 '^{')"
check "--now findings total" "$(q findings.total)" "6"
check "--now cap hits" "$(q cap_hits.count)" "0"

printf 'fix/a\tconstructor\n' > "$tmp/groups2.tsv"
json="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --groups "$tmp/groups2.tsv" | grep -m1 '^{')"
check "proto-named group" "$(q groups.constructor.branches)" "1"

{
  f 2026-10-02T00:00:00Z fix/x x1 1 c-1 imp 'no timeout bound on the loop; it hangs'
  f 2026-10-02T09:00:00Z fix/x x2 2 c-2 imp 'NUL-delimited paths are split on newline'
  f 2026-10-02T05:00:00Z fix/y y1 1 c-1 imp 'NUL-delimited paths are split on newline'
} > "$tmp/overlap.jsonl"
json="$(CR_LEDGER="$tmp/overlap.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" | grep -m1 '^{')"
check "overlap repeat count" "$(q repeat.vs_earlier_prs.count)" "1"

: > "$tmp/empty.jsonl"
CR_LEDGER="$tmp/empty.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" > "$tmp/e.out" 2>&1
check "empty ledger exits 0" "$?" "0"
json="$(grep -m1 '^{' "$tmp/e.out")"
check "empty ledger is JSON with zero branches" "$(q branches)" "0"
CR_LEDGER="$tmp/missing.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" > "$tmp/m.out" 2>&1
check "missing ledger exits 2" "$?" "2"
check "missing ledger names the path" "$(grep -c "$tmp/missing.jsonl" "$tmp/m.out")" "1"
check "missing ledger prints no JSON" "$(grep -c '^{' "$tmp/m.out")" "0"

( cd "$tmp" && env -u CR_LEDGER GIT_CEILING_DIRECTORIES="$tmp/.." bash "$CM" --known "$K" ) > "$tmp/nr.out" 2>&1
check "outside a repo exits 2" "$?" "2"

printf 'garbage\n{not json\nnull\n' > "$tmp/allbad.jsonl"
CR_LEDGER="$tmp/allbad.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" > "$tmp/ab.out" 2>&1
check "all-malformed ledger exits 2" "$?" "2"
check "all-malformed prints no JSON" "$(grep -c '^{' "$tmp/ab.out")" "0"

printf 'garbage\n' > "$tmp/mixed.jsonl"; cat "$L" >> "$tmp/mixed.jsonl"
CR_LEDGER="$tmp/mixed.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" > "$tmp/mx.out" 2> "$tmp/mx.err"
check "mixed ledger exits 0" "$?" "0"
json="$(grep -m1 '^{' "$tmp/mx.out")"
check "skipped lines counted in JSON" "$(q ledger_lines_skipped)" "1"
check "skipped lines noted on stderr" "$(grep -c 'skipped 1 of' "$tmp/mx.err")" "1"

CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$tmp/nope.json" > "$tmp/k1.out" 2>&1
check "missing --known exits 2" "$?" "2"
printf '{oops' > "$tmp/badknown.json"
CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$tmp/badknown.json" > "$tmp/k2.out" 2>&1
check "unparsable --known exits 2" "$?" "2"

CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --groups "$tmp/nogroups.tsv" > "$tmp/g.out" 2>&1
check "missing --groups exits 2" "$?" "2"
check "missing --groups has no stack trace" "$(grep -c ' at ' "$tmp/g.out")" "0"
check "missing --groups names the file" "$(grep -c 'nogroups.tsv' "$tmp/g.out")" "1"

json="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-01T00:03:00Z --known "$K" | grep -m1 '^{')"
check "amend after --now ignored" "$(q findings.by_verdict.disproved)" "undef"

CR_LEDGER="$L" bash "$CM" --now not-a-date --known "$K" > "$tmp/bad.out" 2>&1
check "invalid --now exits 2" "$?" "2"

CR_LEDGER="$tmp" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" > "$tmp/d.out" 2>&1
check "unreadable ledger exits 2" "$?" "2"

{ echo null; echo 42; cat "$L"; } > "$tmp/nulls.jsonl"
json="$(CR_LEDGER="$tmp/nulls.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" | grep -m1 '^{')"
check "null record skipped" "$(q findings.total)" "8"

CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --days 99999999999 --known "$K" > "$tmp/h.out" 2>&1
check "huge --days exits 2" "$?" "2"

{
  cat "$L"
  echo '{"kind":"attempt","ts":"2026-10-01T02:30:00Z","branch":"fix/a","head":"a3","model":"claude","status":"ok","hour_utc":2,"artifact":"diff","perspective":"off","responding_model":"claude-opus-5-5","attempt":1,"duration_secs":20,"detail":"rc=0"}'
  echo '{"kind":"attempt","ts":"2026-10-05T03:30:00Z","branch":"fix/b","head":"b4","model":"claude","status":"error","hour_utc":3,"artifact":"diff","perspective":"off","responding_model":"claude-opus-5-5","attempt":1,"duration_secs":0,"detail":"rc=5: critic-first-pass.sh: claude critic SKIPPED (api lane is OFF (set HIMMEL_API_LANE=on)) - clean no-op"}'
  echo '{"kind":"attempt","ts":"2026-10-05T03:30:30Z","branch":"fix/b","head":"b4","model":"claude","status":"skipped","hour_utc":3,"artifact":"diff","perspective":"off","responding_model":"claude-opus-5-5","attempt":1,"detail":"rc=5: critic-first-pass.sh: claude critic SKIPPED (api lane is OFF) - clean no-op"}'
  echo '{"kind":"attempt","ts":"2026-10-05T03:31:00Z","branch":"fix/b","head":"b4","model":"codex","status":"ok","hour_utc":3,"artifact":"diff","perspective":"off","attempt":1,"duration_secs":11,"detail":"rc=0"}'
} > "$tmp/split.jsonl"
LF="$tmp/launches.jsonl"
{
  echo '{"ts":"2026-10-01T02:30:05Z","job_id":"cr-claude-critic-4242","account":"A","organization_id":"redacted","key_id":"A-pilot","cycle_id":"2026-10","model":"claude-opus-5-5","budget_usd":"1.00","source":"operator-chief-snapshot","outcome":"settled","cost_usd":"0.400000","rc":0,"kind":"critic","cache_ttl":"5m","input_tokens":2,"cache_creation_tokens":34847,"cache_read_tokens":1250}'
  echo '{"ts":"2026-10-03T00:00:00Z","job_id":"cr-claude-critic-4343","account":"A","organization_id":"redacted","key_id":"A-pilot","cycle_id":"2026-10","model":"claude-opus-5-5","budget_usd":"1.00","source":"operator-chief-snapshot","outcome":"settled","cost_usd":"0.990000","rc":0,"kind":"critic","cache_ttl":"5m","input_tokens":2,"cache_creation_tokens":1,"cache_read_tokens":1}'
  echo '{"ts":"2026-10-01T02:30:06Z","job_id":"api-1","account":"B","organization_id":"redacted","key_id":"B-pilot","cycle_id":"2026-10","model":"sonnet","budget_usd":"1.00","source":"operator-chief-snapshot","outcome":"settled","cost_usd":"0.370000","rc":0,"kind":"other","cache_ttl":"5m","input_tokens":2,"cache_creation_tokens":1,"cache_read_tokens":1}'
} > "$LF"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$LF" | grep -m1 '^{')"
check "split critic branches" "$(q critic_split.critic.branches)" "1"
check "split critic p90" "$(q critic_split.critic.p90)" "3"
check "split no-critic branches" "$(q critic_split.no_critic.branches)" "1"
check "split no-critic cap hits" "$(q critic_split.no_critic.cap_hits)" "1"
check "split critic cost total" "$(q critic_split.critic.cost_usd_total)" "0.4"
check "split critic cost per PR" "$(q critic_split.critic.cost_usd_per_pr)" "0.4"
check "split critic cost joined" "$(q critic_split.critic.cost_joined)" "1"
check "split unjoined critic launches" "$(q critic_split.launches_unjoined)" "1"
check "split failed attempts counted (a skipped attempt is not a failure)" "$(q critic_split.critic_attempts_failed)" "1"

{
  cat "$tmp/split.jsonl"
  echo '{"kind":"attempt","ts":"2026-10-01T02:45:00Z","branch":"fix/a","head":"a3","model":"claude","status":"ok","hour_utc":2,"artifact":"diff","perspective":"off","responding_model":"claude-opus-5-5","attempt":1,"duration_secs":20,"detail":"rc=0"}'
} > "$tmp/split2.jsonl"
json="$(CR_LEDGER="$tmp/split2.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$LF" | grep -m1 '^{')"
check "split two calls one launch: partly unjoined" "$(q critic_split.critic.cost)" "partly unjoined"
check "split one call one launch: joined" "$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$LF" | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).critic_split.critic.cost))')" "joined"

{
  echo '{"ts":"2026-10-02T09:00:00Z","job_id":"cr-claude-critic-5151","kind":"critic","outcome":"settled","cost_usd":"0.770000","rc":0,"branch":"fix/a","head":"a3","pr":77}'
} > "$tmp/keyed.jsonl"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/keyed.jsonl" | grep -m1 '^{')"
check "keyed launch joins without a timestamp match" "$(q critic_split.critic.cost_usd_total)" "0.77"
check "keyed launch: cost joined" "$(q critic_split.critic.cost)" "joined"
sed 's/"branch":"fix\/a"/"branch":"fix\/zzz"/' "$tmp/keyed.jsonl" | sed 's/2026-10-02T09:00:00Z/2026-10-01T02:30:05Z/' > "$tmp/keyed-other.jsonl"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/keyed-other.jsonl" | grep -m1 '^{')"
check "keyed launch of another branch does not join by time" "$(q critic_split.critic.cost_usd_total)" "null"

sed 's/"head":"a3"/"head":"a30"/' "$tmp/keyed.jsonl" > "$tmp/keyed-prefix.jsonl"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/keyed-prefix.jsonl" | grep -m1 '^{')"
check "keyed launch with a prefix-only head does not join" "$(q critic_split.critic.cost_usd_total)" "null"

echo '{"ts":"2026-10-01T02:30:05Z","job_id":"cr-claude-critic-5252","kind":"critic","outcome":"settled","cost_usd":"0.500000","rc":0,"branch":"fix/a","head":""}' > "$tmp/keyed-partial.jsonl"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/keyed-partial.jsonl" | grep -m1 '^{')"
check "partially keyed launch does not join by time" "$(q critic_split.critic.cost_usd_total)" "null"
{
  echo '{"ts":"2026-10-02T09:00:00Z","job_id":"cr-claude-critic-5353","kind":"critic","outcome":"settled","cost_usd":"0.900000","rc":0,"branch":"fix/a","head":"a3"}'
  echo '{"ts":"2026-10-01T02:30:05Z","job_id":"cr-claude-critic-5454","kind":"critic","outcome":"settled","cost_usd":"0.300000","rc":0,"branch":"fix/a","head":"a3"}'
} > "$tmp/keyed-two.jsonl"
json="$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/keyed-two.jsonl" | grep -m1 '^{')"
check "keyed match prefers the closest timestamp" "$(q critic_split.critic.cost_usd_total)" "0.3"

json="$(CR_LEDGER="$L" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$LF" | grep -m1 '^{')"
check "split with no critic runs: critic branches" "$(q critic_split.critic.branches)" "0"
check "split with no critic runs: cost null" "$(q critic_split.critic.cost_usd_total)" "null"
check "split with no critic runs: all in no-critic" "$(q critic_split.no_critic.branches)" "2"

json="$(HOME="$tmp/nohome" CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split | grep -m1 '^{')"
check "split default launches absent: cost null" "$(q critic_split.critic.cost_usd_total)" "null"
CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-10-09T00:00:00Z --known "$K" --critic-split --launches "$tmp/nolaunch.jsonl" > "$tmp/l.out" 2>&1
check "missing --launches exits 2" "$?" "2"

_PK='HIMMEL-'
FX="$HERE/testdata/cr-round-metrics"; SL="$FX/scorecard-ledger.jsonl"; KN="$FX/known.json"
printf '{"tickets":[],"slices":[]}\n' > "$tmp/no-slices.json"
sc() { CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" "$@"; }
json="$(sc | grep -m1 '^{')"

check "one_round_rate_fixture: 1 of 5 branches passes in one round" "$(q one_round_rate)" "0.2"
check "one_round_rate_fixture: the all view is the headline" "$(q views.all.one_round_rate)" "0.2"
check "cap_hit_rate_fixture: 2 of 5 branches pass the cap" "$(q cap_hit_rate)" "0.4"
check "cap_hit_rate_fixture: the all view" "$(q views.all.cap_hit_rate)" "0.4"
check "round_quality_fixture: 8 of 10 judged rounds end fixed or agreed" "$(q round_quality.rate)" "0.8"
check "round_quality_fixture: good rounds" "$(q round_quality.good)" "8"
check "round_quality_fixture: judged rounds" "$(q round_quality.judged)" "10"
check "no_cr_only_view: C1 without CodeRabbit-only rounds" "$(q views.no_cr_only.one_round_rate)" "0.6"
check "no_cr_only_view: C2 without CodeRabbit-only rounds" "$(q views.no_cr_only.cap_hit_rate)" "0.2"
check "no_cr_only_view: CodeRabbit-only rounds counted" "$(q cr_only_rounds)" "4"
check "severity_casefold: Important and Critical fold to imp and crit" "$(q findings.by_severity)" '{"crit":2,"imp":10,"sug":2}'
check "severity_casefold: the total still holds" "$(q findings.total)" "14"
check "gating_disproved_by_critic_fixture: codex" "$(q gating_disproved_by_critic.codex)" '{"gating":7,"graded":7,"disproved":1,"share":0.143}'
check "gating_disproved_by_critic_fixture: coderabbit" "$(q gating_disproved_by_critic.coderabbit)" '{"gating":5,"graded":4,"disproved":1,"share":0.25}'
check "unclassified_share_fixture: 2 of 14 findings no class claims" "$(q unclassified_share)" "0.143"
check "classes: the owner's classes take the findings" "$(q findings.by_class)" '{"quote-class":9,"timeout-class":3,"other":2}'
check "repeat_rate_by_class_fixture: quote-class" "$(q repeat_rate_by_class.quote-class)" '{"findings":9,"repeats":8,"rate":0.889}'
check "repeat_rate_by_class_fixture: timeout-class" "$(q repeat_rate_by_class.timeout-class)" '{"findings":3,"repeats":1,"rate":0.333}'
check "repeat_rate_by_class_fixture: unclassified is not a class" "$(q repeat_rate_by_class.other)" "undef"
check "repeat_rate_by_class_fixture: overall repeats" "$(q repeat.vs_earlier_prs.count)" "9"
check "b2_by_class_fixture: rounds caused by a repeat of the class" "$(q b2_by_class)" '{"quote-class":7}'
check "b2_by_class_fixture: total" "$(q b2_total)" "7"
check "later_reviewer_catches_fixture: catch events" "$(q later_reviewer_catches.total)" "3"
check "later_reviewer_catches_fixture: the denominator is the real findings" "$(q later_reviewer_catches.real_findings)" "10"
check "later_reviewer_catches_fixture: codex missed 3, caught 0" "$(q later_reviewer_catches.by_reviewer.codex)" '{"missed":3,"caught":0}'
check "later_reviewer_catches_fixture: coderabbit missed 0, caught 3" "$(q later_reviewer_catches.by_reviewer.coderabbit)" '{"missed":0,"caught":3}'
check "late_cr_finding_rounds_fixture: round 2+ rounds with a CodeRabbit gating finding" "$(q late_cr_finding_rounds)" "5"
check "ledger rows before the window stay out" "$(q branches)" "5"

lr="$tmp/later.jsonl"
{
  echo '{"kind":"avail","ts":"2026-10-02T00:00:00Z","branch":"fix/l","head":"l1","model":"codex","status":"ok","artifact":"diff","perspective":"off"}'
  echo '{"kind":"finding","ts":"2026-10-02T01:00:00Z","branch":"fix/l","head":"l2","model":"coderabbit","finding_id":"l-1","severity":"imp","file":"scripts/y.sh","line":7,"verdict":"fixed","artifact":"diff","perspective":"off","round":2,"text":"a later catch"}'
} > "$lr"
json="$(CR_LEDGER="$lr" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "later_reviewer_catches_fixture: an ok avail row alone counts as having seen the head" "$(q later_reviewer_catches.by_reviewer.codex)" '{"missed":1,"caught":0}'
{
  cat "$lr"
  echo '{"kind":"finding","ts":"2026-10-02T00:30:00Z","branch":"fix/l","head":"l1","model":"codex","finding_id":"l-0","severity":"imp","file":"scripts/y.sh","line":7,"verdict":"fixed","artifact":"diff","perspective":"off","round":1,"text":"the same line first"}'
} > "$tmp/later2.jsonl"
json="$(CR_LEDGER="$tmp/later2.jsonl" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "later_reviewer_catches_fixture: a reviewer that flagged the same line missed nothing" "$(q later_reviewer_catches.by_reviewer.codex.missed)" "0"
{
  cat "$lr"
  echo '{"kind":"finding","ts":"2026-10-02T02:00:00Z","branch":"fix/l","head":"l3","model":"codex","finding_id":"l-9","severity":"imp","file":"scripts/y.sh","line":7,"verdict":"fixed","artifact":"diff","perspective":"off","round":3,"text":"the same line only afterwards"}'
} > "$tmp/later3.jsonl"
json="$(CR_LEDGER="$tmp/later3.jsonl" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "later_reviewer_catches_fixture: a flag raised only after the catch does not erase the miss" "$(q later_reviewer_catches.by_reviewer.codex.missed)" "1"

json="$(sc --since 2026-10-03T00:00:00Z | grep -m1 '^{')"
check "since_filter: only branches first seen at or after --since" "$(q branches)" "3"
check "since_filter: their findings" "$(q findings.total)" "11"
check "since_filter: the report names the start" "$(q since)" "2026-10-03T00:00:00.000Z"

json="$(sc --split-at 2026-10-03T00:00:00Z,2026-10-05T00:00:00Z | grep -m1 '^{')"
check "split_at_windows: three windows" "$(q splits | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).length))')" "3"
check "split_at_windows: first window branches" "$(q splits.0.branches)" "2"
check "split_at_windows: first window C1" "$(q splits.0.one_round_rate)" "0.5"
check "split_at_windows: second window branches" "$(q splits.1.branches)" "2"
check "split_at_windows: second window C2" "$(q splits.1.cap_hit_rate)" "0.5"
check "split_at_windows: third window starts at the last cut" "$(q splits.2.from)" "2026-10-05T00:00:00.000Z"
check "split_at_windows: third window branches" "$(q splits.2.branches)" "1"
check "split_at_windows: a cut inside the window keeps the window's own start" "$(q splits.0.from)" "2026-09-20T00:00:00.000Z"

pb="$(sc --per-branch)"
check "per_branch_fixture: one JSON line per branch" "$(printf '%s\n' "$pb" | grep -c '^{')" "5"
check "per_branch_fixture: fix/a" "$(printf '%s\n' "$pb" | sed -n 1p)" '{"branch":"fix/a","rounds":1,"findings":1,"gating_by_critic":{"codex":1},"cr_only_rounds":0}'
check "per_branch_fixture: fix/c has a mixed round that is not CodeRabbit-only" "$(printf '%s\n' "$pb" | sed -n 3p)" '{"branch":"fix/c","rounds":4,"findings":5,"gating_by_critic":{"coderabbit":1,"codex":3},"cr_only_rounds":0}'
check "per_branch_fixture: fix/d" "$(printf '%s\n' "$pb" | sed -n 4p)" '{"branch":"fix/d","rounds":2,"findings":2,"gating_by_critic":{"coderabbit":1},"cr_only_rounds":1}'
check "per_branch_fixture: fix/e" "$(printf '%s\n' "$pb" | sed -n 5p)" '{"branch":"fix/e","rounds":4,"findings":4,"gating_by_critic":{"coderabbit":3,"codex":1},"cr_only_rounds":3}'

json="$(CR_LEDGER="$FX/panel-ledger.jsonl" bash "$CM" --now 2026-11-10T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "panel_secs_per_head_fixture: heads after the 20:38Z cut" "$(q panel_secs_per_head.heads)" "3"
check "panel_secs_per_head_fixture: p50" "$(q panel_secs_per_head.p50)" "30"
check "panel_secs_per_head_fixture: p70" "$(q panel_secs_per_head.p70)" "50"
json="$(sc | grep -m1 '^{')"
check "panel_secs_per_head_fixture: no attempts reads null, never zero" "$(q panel_secs_per_head.p50)" "null"

{
  echo '{"kind":"attempt","ts":"2026-11-10T10:00:00Z","branch":"fix/clean","head":"c1","model":"codex","status":"ok","artifact":"diff","perspective":"off","attempt":1,"duration_secs":20}'
  echo '{"kind":"attempt","ts":"2026-11-10T10:00:00Z","branch":"fix/skip","head":"s1","model":"codex","status":"skipped","artifact":"diff","perspective":"off","attempt":1,"duration_secs":0}'
  echo '{"kind":"attempt","ts":"2026-11-01T10:00:00Z","branch":"fix/old","head":"o1","model":"codex","status":"ok","artifact":"diff","perspective":"off","attempt":1,"duration_secs":20}'
  echo '{"kind":"attempt","ts":"2026-11-10T11:00:00Z","branch":"fix/flag","head":"f1","model":"codex","status":"ok","artifact":"diff","perspective":"off","attempt":1,"duration_secs":20}'
  echo '{"kind":"finding","ts":"2026-11-10T11:01:00Z","branch":"fix/flag","head":"f1","model":"codex","finding_id":"f-1","severity":"imp","file":"scripts/z.sh","line":3,"round":1,"text":"a flag"}'
  echo '{"kind":"finding","ts":"2026-11-10T11:02:00Z","branch":"fix/flag","head":"f2","model":"codex","finding_id":"f-2","severity":"imp","file":"scripts/z.sh","line":4,"round":2,"text":"another flag"}'
} > "$tmp/cleanfirst.jsonl"
json="$(CR_LEDGER="$tmp/cleanfirst.jsonl" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "clean_first_review_in_cohort: a branch with an ok attempt and no findings counts as one round" "$(q branches)" "2"
check "clean_first_review_in_cohort: it is a one-round branch beside a two-round one" "$(q one_round_rate)" "0.5"

mkdir -p "$tmp/mirror"
cat > "$tmp/prs.json" <<'EOF'
[{"number":1,"title":"feat(cr): add x","body":"","mergedAt":"2026-10-02T00:00:00Z","headRefName":"fix/a","headRefOid":"a1","mergeCommit":{"oid":"1111111111111111111111111111111111111111"}},
 {"number":2,"title":"Revert \"feat(cr): add x\" (#1)","body":"","mergedAt":"2026-10-03T00:00:00Z","headRefName":"revert-1","headRefOid":"r1","mergeCommit":{"oid":"2222222222222222222222222222222222222222"}},
 {"number":3,"title":"feat: other","body":"","mergedAt":"2026-10-04T00:00:00Z","headRefName":"fix/o","headRefOid":"o1","mergeCommit":{"oid":"3333333333333333333333333333333333333333"}}]
EOF
json="$(sc --escapes-prs "$tmp/prs.json" --escapes-mirror "$tmp/mirror" | grep -m1 '^{')"
check "escapes_sure_fixture: a reverted PR is one sure escape" "$(q escapes_sure)" "1"
json="$(sc | grep -m1 '^{')"
check "escapes_sure_fixture: no PR list reads null, never zero" "$(q escapes_sure)" "null"

cat > "$tmp/slices.json" <<'EOF'
{"tickets":["T-1","T-2","T-3","T-4","T-5","T-6","T-7","T-8","T-9"],
 "slices":[
  {"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"views.all.one_round_rate","cmp":">=","threshold":0.2,"window_days":14}},
  {"ticket":"T-2","task":"b","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"round_quality.rate","cmp":">=","threshold":0.95,"window_days":14}},
  {"ticket":"T-3","task":"c","kind":"slice","merged_at":"2026-10-10T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"round_quality.rate","cmp":">=","threshold":0.95,"window_days":30}},
  {"ticket":"T-4","task":"d","kind":"measurement"},
  {"ticket":"T-5","task":"e","kind":"slice","dropped":true},
  {"ticket":"T-6","task":"f","kind":"enabler","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":">=","threshold":2,"window_days":0}},
  {"ticket":"T-7","task":"g","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"views.all.cap_hit_rate","cmp":"<=","threshold":0.5,"relative":true,"baseline_value":0.6,"window_days":14}},
  {"ticket":"T-8","task":"h","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"views.all.cap_hit_rate","cmp":"<=","threshold":0.5,"relative":true,"window_days":14}}
 ]}
EOF
printf '{"status":"ok","scored_at":"2026-10-02T00:00:00Z"}\n{"status":"ok","scored_at":"2026-10-03T00:00:00Z"}\n{"status":"ok","scored_at":"2026-09-01T00:00:00Z"}\n{"status":"error","scored_at":"2026-10-04T00:00:00Z"}\n' > "$tmp/results2.jsonl"
printf '{"status":"ok","scored_at":"2026-10-02T00:00:00Z"}\n{"status":"error","scored_at":"2026-10-03T00:00:00Z"}\n' > "$tmp/results1.jsonl"
slice_verdict() { printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices.find(x=>x.ticket===process.argv[1]);console.log(o?o.verdict:"missing")})' "$1"; }
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/slices.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
check "slice_verdict_keep_revert_open: threshold met after the window is keep" "$(slice_verdict T-1)" "keep"
check "slice_verdict_keep_revert_open: threshold missed after the window is revert" "$(slice_verdict T-2)" "revert"
check "slice_verdict_keep_revert_open: a window still running is open" "$(slice_verdict T-3)" "open"
check "slice_verdict_keep_revert_open: a measurement row is measurement" "$(slice_verdict T-4)" "measurement"
check "slice_verdict_keep_revert_open: a dropped row is dropped" "$(slice_verdict T-5)" "dropped"
check "slice_verdict_keep_revert_open: a relative threshold uses the baseline value" "$(slice_verdict T-7)" "revert"
check "slice_verdict_keep_revert_open: a relative threshold with no baseline value stays open" "$(slice_verdict T-8)" "open"
check "slice_verdict_keep_revert_open: the measured value is printed" "$(printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).slices.find(x=>x.ticket==="T-2").value))')" "0.8"
check "enabler_kept_on_baseline_rows: 2 ok rows after the merge keep the enabler" "$(slice_verdict T-6)" "keep"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/slices.json" --results "$tmp/results1.jsonl" | grep -m1 '^{')"
check "enabler_kept_on_baseline_rows: 1 ok row leaves it open" "$(slice_verdict T-6)" "open"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-02T12:00:00Z --known "$KN" --slices "$tmp/slices.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
check "enabler_kept_on_baseline_rows: a row scored after --now is not counted" "$(slice_verdict T-6)" "open"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"eval.a1_clean_flagged_delta","cmp":"<=","threshold":-3,"window_days":14}}]}\n' > "$tmp/unres.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/unres.json" | grep -m1 '^{')"
check "slice_metric_unresolvable: a metric this script does not compute stays open and says so" "$(printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+" "+(o.unresolvable?"flagged":"silent"))})')" "open flagged"
unresolved() { CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$1" | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})'; }
sed 's/"merged_at":"2026-10-01T00:00:00Z"/"merged_at":null/' "$tmp/unres.json" > "$tmp/unmerged.json"
check "slice_metric_unresolvable: an unmerged eval slice is open and not flagged" "$(unresolved "$tmp/unmerged.json")" "open|none"
check "slice_metric_unresolvable: a merged eval slice is open and names the metric" "$(unresolved "$tmp/unres.json")" "open|metric eval.a1_clean_flagged_delta is not computed by this script"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"views.all.one_round_rat","cmp":">=","threshold":0.1,"window_days":14}}]}\n' > "$tmp/typo.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/typo.json" | grep -m1 '^{')"
check "slice_metric_unresolvable: a mistyped metric path is flagged, not left silently open" "$(printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+" "+(o.unresolvable?"flagged":"silent"))})')" "open flagged"
{
  echo '{"kind":"attempt","ts":"2026-11-10T10:00:00Z","branch":"fix/s","head":"s1","model":"codex","status":"ok","artifact":"diff","perspective":"off","attempt":1,"duration_secs":20}'
  echo '{"kind":"finding","ts":"2026-11-15T10:00:00Z","branch":"fix/s","head":"s2","model":"codex","finding_id":"s-1","severity":"imp","file":"scripts/z.sh","line":3,"round":2,"text":"a late flag"}'
} > "$tmp/split.jsonl"
check "clean_first_review_in_cohort: a branch is dated by its first review, not its first finding" "$(CR_LEDGER="$tmp/split.jsonl" bash "$CM" --now 2026-11-20T00:00:00Z --since 2026-11-12T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).branches))')" "0"

cs() { bash "$CM" --check-slices --slices "$tmp/cs.json" "$@" > "$tmp/cs.out" 2>&1; echo $?; }
cat > "$tmp/cs.json" <<'EOF'
{"tickets":["T-1","T-2","T-3","T-4"],
 "slices":[
  {"ticket":"T-1","task":"a","kind":"slice","merged_at":null,"baseline":"SCORECARD-BASELINE","keep":{"metric":"round_quality.rate","cmp":">=","threshold":0.9,"window_days":14}},
  {"ticket":"T-2","task":"b","kind":"slice","merged_at":null,"baseline":"SCORECARD-BASELINE"},
  {"ticket":"T-3","task":"c","kind":"slice","merged_at":null,"keep":{"metric":"round_quality.rate","cmp":">=","threshold":0.9,"window_days":14}},
  {"ticket":"T-5","task":"d","kind":"measurement"}
 ]}
EOF
check "unregistered_merged_slice_fails: a ticket in the list with no row fails the title" "$(cs --pr-title 'feat(cr): [T-4] one more slice')" "1"
check "unregistered_merged_slice_fails: the refusal names the key" "$(grep -c 'T-4' "$tmp/cs.out")" "1"
check "unregistered_merged_slice_fails: a title with a complete row passes" "$(cs --pr-title 'feat(cr): [T-1] a slice')" "0"
check "unregistered_merged_slice_fails: a key outside the list passes" "$(cs --pr-title 'fix: [OTHER-5] unrelated')" "0"
check "unregistered_merged_slice_fails: a title with no key passes" "$(cs --pr-title 'chore: no key at all')" "0"
check "slice_without_keep_line_refused: a slice row with no keep fails its title" "$(cs --pr-title 'feat(cr): [T-2] no keep line')" "1"
check "slice_without_baseline_refused: a slice row with no baseline fails its title" "$(cs --pr-title 'feat(cr): [T-3] no baseline')" "1"
check "check-slices: a title may carry more than one key" "$(cs --pr-title 'feat(cr): [T-1] [T-4] two keys')" "1"
check "check-slices: with no title the whole file is checked and an incomplete row fails" "$(cs)" "1"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"measurement"}]}\n' > "$tmp/cs.json"
check "check-slices: with no title a complete file passes" "$(cs)" "0"
check "check-slices: a measurement row needs neither keep nor baseline" "$(cs --pr-title 'feat: [T-1] measured')" "0"
printf '{"project":"EV","tickets":[5,6],"slices":[{"ticket":5,"task":"a","kind":"measurement"}]}\n' > "$tmp/cs.json"
check "check-slices: a ticket number is read under the file's project key and refuses a title with no row" "$(cs --pr-title 'feat: [EV-6] numbered')" "1"
check "check-slices: a ticket number with a row passes its title" "$(cs --pr-title 'feat: [EV-5] numbered')" "0"
check "check-slices: the shipped slice file is complete" "$(bash "$CM" --check-slices >/dev/null 2>&1; echo $?)" "0"
check "check-slices: the shipped file registers this scorecard's own ticket" "$(bash "$CM" --check-slices --pr-title "feat(cr): [${_PK}9041] one review scorecard" >/dev/null 2>&1; echo $?)" "0"
printf '{oops' > "$tmp/cs.json"
check "check-slices: an unparsable slice file fails" "$(cs --pr-title 'feat: [T-1] x')" "2"
printf '{"tickets":["X-1"],"slices":[{"ticket":"X-1","task":"a","kind":"measurement"}]}\n' > "$tmp/cs-one.json"
check "check-slices: needs no ledger" "$(cd "$tmp" && env -u CR_LEDGER GIT_CEILING_DIRECTORIES="$tmp/.." bash "$CM" --check-slices --slices "$tmp/cs-one.json" --pr-title 'feat: [X-1] y' >/dev/null 2>&1; echo $?)" "0"
check "check-slices: a slice file that lists no tickets fails, so a gutted registry cannot pass every title" "$(cs --slices "$tmp/no-slices.json" --pr-title 'feat: [X-1] y')" "1"
for cmpname in constructor toString __proto__ hasOwnProperty; do
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","baseline":"SCORECARD-BASELINE","keep":{"metric":"round_quality.rate","cmp":"%s","threshold":0.9,"window_days":14}}]}\n' "$cmpname" > "$tmp/cmp.json"
  check "check-slices: an inherited property name ($cmpname) is not a comparator" "$(cs --slices "$tmp/cmp.json" --pr-title 'feat: [T-1] x')" "1"
done
tabl="$tmp/tab-ledger.jsonl"
printf '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"fix/tab","head":"t1","model":"codex","finding_id":"t\\tq","severity":"imp","round":1,"file":"scripts/x.sh","line":1,"verdict":"fixed","text":"unquoted var"}\n' > "$tabl"
json="$(CR_LEDGER="$tabl" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" | grep -m1 '^{')"
check "classify_delimiter_injection: a tab in a finding id cannot change the class" "$(q findings.by_class)" '{"quote-class":1}'
check "check-slices: a missing slice file fails" "$(cs --slices "$tmp/absent.json" --pr-title 'feat: [X-1] y')" "2"

mkdir -p "$tmp/cr"
cat > "$tmp/cr/bundle.jsonl" <<'EOF'
{"pr":10,"runs":[{"id":1,"head_sha":"h10","created_at":"2026-11-01T10:00:00Z","conclusion":"success","jobs":[]}],"statuses":{"h10":[{"state":"success","description":"Review completed","created_at":"2026-11-01T10:12:00Z"}]},"reviews":[{"commit_id":"h10","actionable":3}],"rate_limits":[]}
{"pr":11,"runs":[{"id":2,"head_sha":"h11","created_at":"2026-11-01T10:00:00Z","conclusion":"success","jobs":[]}],"statuses":{},"reviews":[],"rate_limits":["2026-11-01T10:05:00Z"]}
{"pr":12,"runs":[{"id":3,"head_sha":"h12","created_at":"2026-11-01T10:00:00Z","conclusion":"success","jobs":[]}],"statuses":{"h12":[{"state":"success","description":"Review completed","created_at":"2026-11-01T10:30:00Z"}]},"reviews":[],"rate_limits":[]}
{"pr":13,"runs":[{"id":4,"head_sha":"h13","created_at":"2026-11-01T10:00:00Z","conclusion":"success","jobs":[]}],"statuses":{"h13":[{"state":"success","description":"Review skipped","created_at":"2026-11-01T10:01:00Z"}]},"reviews":[],"rate_limits":[]}
EOF
printf '10\tscripts/ci/core-x.sh\n10\tdocs/a.md\n11\tscripts/ci/core-y.sh\n12\tscripts/lib/trusted.sh\n13\tdocs/readme.md\n' > "$tmp/cr/pr-files.tsv"
printf '^scripts/ci/core-[xy][.]sh$\n' > "$tmp/cr/core-paths.txt"
printf '# a comment\n^scripts/lib/trusted[.]sh$\n' > "$tmp/cr/trust-paths.txt"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" --coderabbit-bundle "$tmp/cr/bundle.jsonl" --pr-files "$tmp/cr/pr-files.tsv" --core-paths "$tmp/cr/core-paths.txt" --trust-paths "$tmp/cr/trust-paths.txt" | grep -m1 '^{')"
check "rate_limited_from_bundle: one head read as rate limited" "$(q coderabbit.rate_limited)" "1"
check "rate_limited_from_bundle: the head states are the bundle's" "$(q coderabbit.heads)" '{"total":4,"flagged":1,"clean":1,"skipped":1,"rate_limited":1,"absent":0}'
check "rate_limited_from_bundle: latency p50, p70, p90" "$(q coderabbit.latency_min)" '{"n":2,"p50":12,"p70":30,"p90":30}'
check "reviewed_share_by_tier_fixture: Deep" "$(q coderabbit.reviewed_share_by_tier.deep)" '{"prs":2,"reviewed":1,"share":0.5,"unreviewed_share":0.5}'
check "reviewed_share_by_tier_fixture: Standard" "$(q coderabbit.reviewed_share_by_tier.standard)" '{"prs":1,"reviewed":1,"share":1,"unreviewed_share":0}'
check "reviewed_share_by_tier_fixture: Light" "$(q coderabbit.reviewed_share_by_tier.light)" '{"prs":1,"reviewed":0,"share":0,"unreviewed_share":1}'
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" --coderabbit-bundle "$tmp/cr/bundle.jsonl" | grep -m1 '^{')"
check "reviewed_share_by_tier_fixture: no PR file list means no tiers, never a guess" "$(q coderabbit.reviewed_share_by_tier)" "null"
sed 's/"pr":10,/"pr":"a\/b",/' "$tmp/cr/bundle.jsonl" > "$tmp/cr/bundle-slash.jsonl"
printf 'a/b\tscripts/ci/core-x.sh\n' > "$tmp/cr/pr-files-slash.tsv"
check "reviewed_share_by_tier_fixture: a PR id with a slash cannot steer the scratch file path" "$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/no-slices.json" --coderabbit-bundle "$tmp/cr/bundle-slash.jsonl" --pr-files "$tmp/cr/pr-files-slash.tsv" --core-paths "$tmp/cr/core-paths.txt" --trust-paths "$tmp/cr/trust-paths.txt" >/dev/null 2>&1; echo $?)" "0"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"BASELINE-POST-S5","keep":{"metric":"coderabbit.reviewed_share_by_tier.deep.unreviewed_share","cmp":"<=","threshold":0.6,"relative":true,"baseline_value":1,"window_days":14}}]}\n' > "$tmp/cr-slice.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/cr-slice.json" --coderabbit-bundle "$tmp/cr/bundle.jsonl" --pr-files "$tmp/cr/pr-files.tsv" --core-paths "$tmp/cr/core-paths.txt" --trust-paths "$tmp/cr/trust-paths.txt" | grep -m1 '^{')"
check "slice_verdict_keep_revert_open: bundle reviews outside the slice window do not decide it" "$(slice_verdict T-1)" "open"
sed 's/2026-10-01T00:00:00Z/2026-10-25T00:00:00Z/' "$tmp/cr-slice.json" > "$tmp/cr-slice2.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$tmp/cr-slice2.json" --coderabbit-bundle "$tmp/cr/bundle.jsonl" --pr-files "$tmp/cr/pr-files.tsv" --core-paths "$tmp/cr/core-paths.txt" --trust-paths "$tmp/cr/trust-paths.txt" | grep -m1 '^{')"
check "slice_verdict_keep_revert_open: a CodeRabbit metric is read from the bundle reviews inside the window" "$(slice_verdict T-1)" "keep"
cr_verdict() {
  json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$1" --coderabbit-bundle "$2" --pr-files "$tmp/cr/pr-files.tsv" --core-paths "$tmp/cr/core-paths.txt" --trust-paths "$tmp/cr/trust-paths.txt" | grep -m1 '^{')"
  slice_verdict T-1
}
with_revert() { sed "s|\"window_days\":14}}|\"window_days\":14},\"revert\":$1}|" "$tmp/cr-slice2.json" > "$tmp/cr-guard.json"; }
with_revert '{"metric":"round_quality.rate","cmp":"<","threshold":1,"relative":true,"baseline_value":null,"window_days":14}'
check "revert_guard: keep met but the revert baseline is missing is never keep" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "open"
with_revert '{"metric":"no.such.metric","cmp":"<","threshold":1,"window_days":14}'
check "revert_guard: keep met but the revert metric is unavailable is never keep" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "open"
with_revert '{"metric":"b2_total","cmp":">","threshold":100,"window_days":14}'
check "revert_guard: an evaluable revert line that is not met leaves keep" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "keep"
cr_review() {
  printf '{"pr":10,"runs":[{"id":1,"head_sha":"h10","created_at":"2026-11-01T10:00:00Z","conclusion":"success","jobs":[]}],"statuses":%s,"reviews":%s,"rate_limits":[]}\n' "$1" "$2" > "$tmp/cr/bundle-cut.jsonl"
  sed -n 2p "$tmp/cr/bundle.jsonl" >> "$tmp/cr/bundle-cut.jsonl"
  cr_verdict "$tmp/cr-slice2.json" "$tmp/cr/bundle-cut.jsonl"
}
check "window_cutoff: a review inside the window counts" "$(cr_review '{}' '[{"commit_id":"h10","actionable":3,"submitted_at":"2026-11-08T00:00:00Z"}]')" "keep"
check "window_cutoff: a review after the window end does not count toward keep" "$(cr_review '{}' '[{"commit_id":"h10","actionable":3,"submitted_at":"2026-11-08T00:00:01Z"}]')" "revert"
check "window_cutoff: a status after the window end does not count toward keep" "$(cr_review '{"h10":[{"state":"success","description":"Review completed","created_at":"2026-11-09T10:12:00Z"}]}' '[]')" "revert"
with_revert '{"metric":"b2_total","cmp":"<","threshold":null,"relative":true,"baseline_value":5,"window_days":14}'
check "revert_guard: a null revert threshold is not zero" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "open"
with_revert '{"cmp":"<","threshold":1,"window_days":14}'
check "revert_guard: a revert line with no metric is never keep" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "open"
late_slice() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"views.all.cap_hit_rate","cmp":"<=","threshold":0.5,"window_days":14},"revert":{"metric":"round_quality.rate","cmp":"<","threshold":0.5,"window_days":14}}]}\n' > "$tmp/late-slice.json"
  json="$(CR_LEDGER="$1" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$tmp/late-slice.json" | grep -m1 '^{')"
  slice_verdict T-1
}
{
  echo '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"fix/late","head":"l1","finding_id":"c-1","model":"codex","severity":"imp","file":"a.sh","line":1,"text":"x","round":1}'
  echo '{"kind":"amend","ts":"2026-10-03T00:00:00Z","target_head":"l1","finding_id":"c-1","set":{"verdict":"disproved"}}'
} > "$tmp/late.jsonl"
check "window_cutoff: the ledger inside the window decides the slice" "$(late_slice "$tmp/late.jsonl")" "revert"
cp "$tmp/late.jsonl" "$tmp/late-amend.jsonl"
echo '{"kind":"amend","ts":"2026-10-16T00:00:00Z","target_head":"l1","finding_id":"c-1","set":{"verdict":"fixed"}}' >> "$tmp/late-amend.jsonl"
check "window_cutoff: an amendment after the window end cannot lift a revert" "$(late_slice "$tmp/late-amend.jsonl")" "revert"
sed 's/"disproved"/"fixed"/' "$tmp/late.jsonl" > "$tmp/late-finding.jsonl"
echo '{"kind":"finding","ts":"2026-10-16T00:00:00Z","branch":"fix/late","head":"l4","finding_id":"c-4","model":"codex","severity":"imp","file":"a.sh","line":2,"text":"x","round":4}' >> "$tmp/late-finding.jsonl"
check "window_cutoff: a finding after the window end does not count against the slice" "$(late_slice "$tmp/late-finding.jsonl")" "keep"
cp "$tmp/late.jsonl" "$tmp/undated-amend.jsonl"
echo '{"kind":"amend","target_head":"l1","finding_id":"c-1","set":{"verdict":"fixed"}}' >> "$tmp/undated-amend.jsonl"
check "window_cutoff: an undated amendment cannot lift a revert" "$(late_slice "$tmp/undated-amend.jsonl")" "revert"
echo '{"kind":"finding","ts":"2026-10-02T00:00:00Z","branch":"fix/late","head":"l1","finding_id":"c-1","model":"codex","severity":"imp","file":"a.sh","line":1,"text":"x","round":1,"verdict":"disproved"}' > "$tmp/inline.jsonl"
edge() {
  cp "$tmp/inline.jsonl" "$tmp/edge.jsonl"
  printf '{"kind":"amend","ts":"%s","target_head":"l1","finding_id":"c-1","set":{"verdict":"%s"}}\n' "$@" >> "$tmp/edge.jsonl"
  late_slice "$tmp/edge.jsonl"
}
check "window_cutoff: an amendment before the window start does not apply" "$(edge 2026-09-30T23:59:59Z fixed)" "revert"
check "window_cutoff: an amendment exactly at the window start applies" "$(edge 2026-10-01T00:00:00Z fixed)" "keep"
check "window_cutoff: an amendment exactly at the window end applies" "$(edge 2026-10-15T00:00:00Z fixed)" "keep"
check "window_cutoff: an amendment one second after the window end does not apply" "$(edge 2026-10-15T00:00:01Z fixed)" "revert"
check "window_cutoff: equal timestamps keep file order, the later line wins" "$(edge 2026-10-03T00:00:00Z disproved 2026-10-03T00:00:00Z fixed)" "keep"
check "window_cutoff: equal timestamps keep file order, reversed" "$(edge 2026-10-03T00:00:00Z fixed 2026-10-03T00:00:00Z disproved)" "revert"
sed 's/"disproved"/"fixed"/' "$tmp/inline.jsonl" > "$tmp/end-finding.jsonl"
echo '{"kind":"finding","ts":"2026-10-15T00:00:00Z","branch":"fix/late","head":"l4","finding_id":"c-4","model":"codex","severity":"imp","file":"a.sh","line":2,"text":"x","round":4}' >> "$tmp/end-finding.jsonl"
check "window_cutoff: a finding exactly at the window end counts" "$(late_slice "$tmp/end-finding.jsonl")" "revert"
running() {
  sed "s/\"metric\":\"round_quality.rate\",/$1/" "$tmp/late-slice.json" > "$tmp/running-slice.json"
  json="$(CR_LEDGER="$tmp/inline.jsonl" bash "$CM" --now 2026-10-10T00:00:00Z --known "$KN" --slices "$tmp/running-slice.json" | grep -m1 '^{')"
  printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})'
}
check "revert_guard: a running window names a revert metric it cannot read" "$(running '"metric":"no.such.metric",')" "open|revert guard no.such.metric cannot be evaluated"
check "revert_guard: a running window names a revert line with no metric" "$(running '')" "open|revert guard with no metric cannot be evaluated"
cp "$tmp/late.jsonl" "$tmp/older-amend.jsonl"
echo '{"kind":"amend","ts":"2026-10-02T12:00:00Z","target_head":"l1","finding_id":"c-1","set":{"verdict":"fixed"}}' >> "$tmp/older-amend.jsonl"
check "window_cutoff: an older amendment appended later cannot overwrite a newer verdict" "$(late_slice "$tmp/older-amend.jsonl")" "revert"
with_revert '{"metric":"constructor.length","cmp":"<","threshold":0.5,"window_days":14}'
check "revert_guard: an inherited property is not a metric" "$(cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl")" "open"
enabler() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"%s","cmp":">=","threshold":2,"window_days":0}%s}]}\n' "$1" "$2" > "$tmp/enabler.json"
  json="$(CR_LEDGER="${3:-$SL}" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/enabler.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
  printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})'
}
check "enabler_guard: only the row-count metric is counted from result rows" "$(enabler eval.a1_clean_flagged_delta '')" "open|metric eval.a1_clean_flagged_delta is not computed by this script"
check "enabler_guard: an unreadable revert line is never keep" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"eval.a2_defects_lost","cmp":">","threshold":0}')" "open|revert guard eval.a2_defects_lost cannot be evaluated"
check "enabler_guard: a met revert line reverts" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"b2_total","cmp":"<","threshold":100}')" "revert|none"
check "enabler_guard: an evaluable revert line that is not met leaves keep" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"b2_total","cmp":">","threshold":100}')" "keep|none"
check "falsy_revert: an empty revert line on an enabler is never keep" "$(enabler testset_baseline_rows_ok ',"revert":""')" "open|revert guard with no metric cannot be evaluated"
with_revert '""'
cr_verdict "$tmp/cr-guard.json" "$tmp/cr/bundle.jsonl" >/dev/null
check "falsy_revert: an empty revert line on a slice is never keep" "$(printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})')" "open|revert guard with no metric cannot be evaluated"
for falsy in '""' false 0; do
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":">=","threshold":2,"window_days":0},"revert":%s}]}\n' "$falsy" > "$tmp/cs.json"
  check "falsy_revert: check-slices refuses a revert line of $falsy" "$(cs)" "1"
done
check "falsy_revert: the refusal names the revert line" "$(grep -c 'a readable revert line' "$tmp/cs.out")" "1"
sed 's/"revert":0/"revert":null/' "$tmp/cs.json" > "$tmp/cs-null.json"
check "falsy_revert: a null revert line is an absent one" "$(cs --slices "$tmp/cs-null.json")" "0"
check "enabler_window: the revert line is read over its own window_days" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"cap_hit_rate","cmp":">","threshold":0.5,"window_days":14}' "$tmp/late-finding.jsonl")" "keep|none"
check "enabler_window: without window_days the revert line is read up to now" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"cap_hit_rate","cmp":">","threshold":0.5}' "$tmp/late-finding.jsonl")" "revert|none"
unread="open|revert guard b2_total cannot be evaluated"
check "cmp_type: an array comparator on a revert line is never keep" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"b2_total","cmp":[">"],"threshold":100}')" "$unread"
for window in '"14d"' -1 true; do
  check "window_type: a revert window_days of $window is never keep" "$(enabler testset_baseline_rows_ok ",\"revert\":{\"metric\":\"b2_total\",\"cmp\":\">\",\"threshold\":100,\"window_days\":$window}")" "$unread"
done
check "window_type: a malformed revert window cannot revert either" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"b2_total","cmp":"<","threshold":100,"window_days":"14d"}')" "$unread"
row() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":%s,"threshold":2,"window_days":0},"revert":{"metric":"b2_total","cmp":%s,"threshold":1,"window_days":%s}}]}\n' "$1" "$2" "$3" > "$tmp/cs.json"
  cs
}
check "cmp_type: check-slices takes a well-formed row" "$(row '">="' '">"' 14)" "0"
check "cmp_type: check-slices refuses an array comparator on a keep line" "$(row '[">="]' '">"' 14)" "1"
check "cmp_type: check-slices refuses an array comparator on a revert line" "$(row '">="' '[">"]' 14)" "1"
for window in '"14d"' -1 true '{}'; do
  check "window_type: check-slices refuses a revert window_days of $window" "$(row '">="' '">"' "$window")" "1"
done
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":[">="],"threshold":2,"window_days":0}}]}\n' > "$tmp/enabler.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/enabler.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
check "cmp_type: an array comparator on a keep line is never keep" "$(slice_verdict T-1)" "open"
sed 's/"disproved"/"fixed"/' "$tmp/inline.jsonl" > "$tmp/inline-fixed.jsonl"
ordinary() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"branches","cmp":">=","threshold":1,"window_days":%s},"revert":{"metric":"cap_hit_rate","cmp":">","threshold":0.5,"window_days":%s}}]}\n' "$1" "$2" > "$tmp/ordinary.json"
  json="$(CR_LEDGER="${4:-$tmp/late-finding.jsonl}" bash "$CM" --now "${3:-2026-11-20T00:00:00Z}" --known "$KN" --slices "$tmp/ordinary.json" | grep -m1 '^{')"
  slice_verdict T-1
}
check "slice_window: a revert window shorter than keep's is honored" "$(ordinary 19 14)" "keep"
check "slice_window: a revert window longer than keep's is honored" "$(ordinary 14 19)" "revert"
check "slice_window: a revert window equal to keep's reads the same span" "$(ordinary 19 19)" "revert"
check "slice_window: a revert window of zero reads up to now" "$(ordinary 14 0)" "revert"
check "revert_window_hold: keep is held while a longer revert window runs" "$(ordinary 14 19 2026-10-15T12:00:00Z)" "open"
check "revert_window_hold: a met revert line does not wait for its window" "$(ordinary 14 19 2026-10-18T00:00:00Z)" "revert"
check "revert_window_hold: keep is issued once both windows have closed" "$(ordinary 14 19 2026-11-20T00:00:00Z "$tmp/inline-fixed.jsonl")" "keep"
check "revert_window_hold: an enabler is held while its revert window runs" "$(enabler testset_baseline_rows_ok ',"revert":{"metric":"b2_total","cmp":">","threshold":100,"window_days":30}')" "open|none"
check "negative_keep_window: a slice with a negative keep window stays open" "$(ordinary -1 14)" "open"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":">=","threshold":2,"window_days":-1}}]}\n' > "$tmp/cs.json"
json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/cs.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
check "negative_keep_window: an enabler with a negative keep window stays open" "$(slice_verdict T-1)" "open"
check "negative_keep_window: check-slices refuses it" "$(cs)" "1"
check "negative_keep_window: the refusal names the keep line" "$(grep -c 'a keep line' "$tmp/cs.out")" "1"
fortnight() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"%s","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"%s","cmp":">=","threshold":%s,"window_days":14},"revert":%s}]}\n' "$1" "$2" "$3" "$4" > "$tmp/fortnight.json"
  json="$(CR_LEDGER="$tmp/late-finding.jsonl" bash "$CM" --now "$5" --known "$KN" --slices "$tmp/fortnight.json" --results "$tmp/results2.jsonl" | grep -m1 '^{')"
  printf '%s\n' "$json" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})'
}
short='{"metric":"b2_total","cmp":">","threshold":100,"window_days":7}'
check "keep_deadline: an enabler waits for its own keep window past a shorter revert window" "$(fortnight enabler testset_baseline_rows_ok 2 "$short" 2026-10-10T00:00:00Z)" "open|none"
check "keep_deadline: an enabler with no revert line waits for its keep window" "$(fortnight enabler testset_baseline_rows_ok 2 null 2026-10-10T00:00:00Z)" "open|none"
check "keep_deadline: an enabler is kept once its keep window has closed" "$(fortnight enabler testset_baseline_rows_ok 2 "$short" 2026-10-20T00:00:00Z)" "keep|none"
counted() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"enabler","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"testset_baseline_rows_ok","cmp":">=","threshold":2,"window_days":%s}}]}\n' "$1" > "$tmp/counted.json"
  printf '{"status":"ok","scored_at":"%s"}\n{"status":"ok","scored_at":"%s"}\n' "$2" "$3" > "$tmp/counted.jsonl"
  json="$(CR_LEDGER="$SL" bash "$CM" --now 2026-10-20T00:00:00Z --known "$KN" --slices "$tmp/counted.json" --results "$tmp/counted.jsonl" | grep -m1 '^{')"
  slice_verdict T-1
}
check "enabler_count: rows scored after the keep window are not counted" "$(counted 14 2026-10-16T00:00:00Z 2026-10-17T00:00:00Z)" "open"
check "enabler_count: a row scored at the window end is counted" "$(counted 14 2026-10-02T00:00:00Z 2026-10-15T00:00:00Z)" "keep"
check "enabler_count: a zero keep window counts up to now" "$(counted 0 2026-10-16T00:00:00Z 2026-10-17T00:00:00Z)" "keep"
check "blind_guard: a missed keep line cannot revert past an unreadable revert line" "$(fortnight slice branches 5 '""' 2026-11-20T00:00:00Z)" "open|revert guard with no metric cannot be evaluated"
check "blind_guard: a missed keep line still reverts past a readable revert line" "$(fortnight slice branches 5 "$short" 2026-11-20T00:00:00Z)" "revert|none"
bounds() {
  printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"2026-10-01T00:00:00Z","baseline":"SCORECARD-BASELINE","keep":%s,"revert":%s}]}\n' "$1" "$2" > "$tmp/cs.json"
  CR_LEDGER="$tmp/late-finding.jsonl" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$tmp/cs.json" 2>/dev/null | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{if(!s)return console.log("no report");const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})'
}
plain='{"metric":"branches","cmp":">=","threshold":1,"window_days":14}'
overflow='{"metric":"branches","cmp":"<","threshold":1e308,"relative":true,"baseline_value":2,"window_days":14}'
ages='{"metric":"branches","cmp":">=","threshold":1,"window_days":100000000}'
check "finite_threshold: an overflowed revert threshold is never met" "$(bounds "$plain" "$overflow")" "open|revert guard branches cannot be evaluated"
check "finite_threshold: an overflowed keep threshold is never keep" "$(bounds "$overflow" null)" "open|none"
check "window_bound: a keep window past the date range stays open" "$(bounds "$ages" null)" "open|none"
check "window_bound: check-slices refuses that keep window" "$(cs)" "1"
check "window_bound: a revert window past the date range is unreadable" "$(bounds "$plain" "$ages")" "open|revert guard branches cannot be evaluated"
check "window_bound: check-slices refuses that revert window" "$(cs)" "1"
bounds "$plain" '{"metric":"branches","cmp":"<","threshold":1,"window_days":36500}' >/dev/null
check "window_bound: a hundred-year window is still accepted" "$(cs)" "0"
printf '{"tickets":["T-1"],"slices":[{"ticket":"T-1","task":"a","kind":"slice","merged_at":"+275760-09-13T00:00:00.000Z","baseline":"SCORECARD-BASELINE","keep":{"metric":"branches","cmp":">=","threshold":1,"window_days":1}}]}\n' > "$tmp/cs.json"
check "date_range: a window ending past the last representable date stays open" "$(CR_LEDGER="$tmp/late-finding.jsonl" bash "$CM" --now 2026-11-20T00:00:00Z --known "$KN" --slices "$tmp/cs.json" 2>/dev/null | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{if(!s)return console.log("no report");const o=JSON.parse(s).slices[0];console.log(o.verdict+"|"+(o.unresolvable||"none"))})')" "open|window end exceeds representable date range"
printf '{"tickets":[9042],"slices":[{"ticket":9042,"task":"a","kind":"slice"},{"ticket":"%s9042","task":"b","kind":"measurement"}]}\n' "$_PK" > "$tmp/cs.json"
check "duplicate_key: the title gate refuses two rows under one key" "$(cs --pr-title "feat(cr): [${_PK}9042] one more slice")" "1"
check "duplicate_key: the title gate names the duplicate" "$(grep -c 'duplicate slice row' "$tmp/cs.out")" "1"
check "duplicate_key: the title gate judges every row of the key" "$(grep -c 'its row lacks' "$tmp/cs.out")" "1"
check "duplicate_key: the whole-file check refuses it too" "$(cs)" "1"
check "duplicate_key: the whole-file check names the duplicate" "$(grep -c 'duplicate slice row' "$tmp/cs.out")" "1"
check "coderabbit section: absent unless a bundle is given" "$(sc | grep -m1 '^{' | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).coderabbit))')" "null"

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
