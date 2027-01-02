#!/usr/bin/env bash
# test-evals-page-gen.sh: suite for evals-page-gen.py; fixture ledgers only, no network.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$ROOT/scripts/handover/evals-page-gen.py"
OLD_GEN="$HERE/evals-page-gen.py"
PAGE="$ROOT/docs/evals/README.md"
DATA="$ROOT/docs/evals/evals-data.json"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/evals-page-test.XXXXXX")" || { echo "test-evals-page-gen: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export CR_LEDGER="$TMP/never.jsonl"
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/never-eval-runs.jsonl"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }
lacks() { case "$2" in *"$3"*) fail "$1: '$3' found";; *) pass "$1";; esac; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-evals-page-gen: python3 not on PATH"; exit 0; }

jget() { python3 -I -c 'import json,sys
v=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("/"): v=v.get(k) if isinstance(v,dict) else None
print(json.dumps(v) if isinstance(v,(dict,list,bool)) or v is None else v)' "$1" "$2"; }

bare_pct() { grep -E '[0-9]%' "$1" | grep -Ev 'as of [0-9]{4}-[0-9]{2}-[0-9]{2}, n = [0-9,]+' || true; }

L="$TMP/ledger.jsonl"
: > "$L"
finding() {
  printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"%s","head":"h1","model":"%s","finding_id":"%s","severity":"imp","verdict":"","artifact":"diff","perspective":"off","text":"claim %s"}\n' "$2" "$1" "$3" "$3" >> "$L"
}
amend() {
  printf '{"kind":"amend","ts":"2026-10-02T10:00:00Z","branch":"%s","target_head":"h1","finding_id":"%s","artifact":"diff","perspective":"off","set":{"verdict":"%s"},"reason":"r"}\n' "$1" "$2" "$3" >> "$L"
}
i=0
while [ "$i" -lt 12 ]; do
  b="a$((i % 2))"; finding alpha "$b" "alpha-$i"
  case "$i" in
    0|1|2|3|4|5) amend "$b" "alpha-$i" agreed;;
    6|7) amend "$b" "alpha-$i" fixed;;
    8|9) amend "$b" "alpha-$i" disproved;;
    10) amend "$b" "alpha-$i" deferred;;
  esac
  i=$((i + 1))
done
i=0
while [ "$i" -lt 50 ]; do
  b="b$((i % 5))"; finding beta "$b" "beta-$i"
  if [ "$i" -lt 45 ]; then amend "$b" "beta-$i" agreed; else amend "$b" "beta-$i" disproved; fi
  i=$((i + 1))
done

C="$TMP/cache-probe.txt"
printf 'cache-probe first-turn\nsession\tstart\tinput\tcache_read\tcache_create\nread-ratio: 97.4%% over 1200000 tokens\nverdict: warm-start warm=9 cold=1\n' > "$C"

E="$TMP/eval-runs.jsonl"
mkrow() {
  python3 -I -c 'import json,sys
sys.path.insert(0, sys.argv[1])
import eval_runs
r = eval_runs.make_row(sys.argv[3], "fixture", json.loads(sys.argv[4]), json.loads(sys.argv[5]), ci=json.loads(sys.argv[6]), gitsha="0" * 40)
r["ts"] = sys.argv[2]
print(json.dumps(r))' "$ROOT/scripts/eval/lib" "$@"
}
pdd_row() {
  mkrow "$1" pdd-share '{"pdd_v":1}' \
    "{\"pdd.pct\":$3,\"pdd.k\":$2,\"pdd.n\":120,\"ticket_first.pct\":0.1917,\"ticket_first.k\":23,\"ticket_first.n\":120,\"red_green.pct\":0.575,\"red_green.k\":69,\"red_green.n\":120}" \
    "{\"pdd.pct\":{\"lo\":$4,\"hi\":$5},\"ticket_first.pct\":{\"lo\":0.1313,\"hi\":0.2712},\"red_green.pct\":{\"lo\":0.4856,\"hi\":0.6598}}"
}
traj_row() {
  mkrow "$1" leg-trajectory "{\"trajectory_v\":$2}" "{\"red_before_green\":$3}" '{}'
}
cal_row() {
  mkrow "$1" lane-quality-calibration "$2" \
    "{\"verdict_kappa\":$3,\"n_verdict\":$4,\"verdict_agree\":$5,\"n_twice\":$4,\"verdict_flips\":2,\"tiebreak_sent\":3,\"tiebreak_grader1\":2,\"tiebreak_grader2\":1,\"tiebreak_missing\":0}" '{}'
}
grader() { printf '{"role":"%s","model":"%s","effort":"high","lane":"%s","vendor":"%s"}' "$@"; }
CAL_A="[$(grader grader1 gpt-x codex openai),$(grader grader2 google/gemini-x openrouter google),$(grader tiebreak deepseek/deepseek-x openrouter deepseek)]"
CAL_B="[$(grader grader1 opus native anthropic),$(grader grader2 google/gemini-x openrouter google),$(grader tiebreak deepseek/deepseek-x openrouter deepseek)]"
{
  pdd_row 2026-10-23T10:00:00Z 3 0.025 0.0085 0.0711
  pdd_row 2026-10-24T23:52:30Z 13 0.1083 0.0644 0.1766
  traj_row 2026-10-24T10:00:00Z 1 true
  traj_row 2026-10-25T01:00:00Z 2 0
  traj_row 2026-10-25T02:00:00Z 2 null
  mkrow 2026-10-24T19:25:56Z review-panel '{"critics":["beta"]}' \
    '{"panel.recall":0.75,"defects":12,"cases":24}' '{"panel.recall":{"lo":0.4677,"hi":0.9111}}'
  cal_row 2026-10-23T10:00:00Z '{"judge_models":["opus"],"judge2":null,"model_graded":false}' 0.9 10 9
  cal_row 2026-10-24T10:00:00Z "{\"models\":[\"m-a\"],\"model_graded\":true,\"graders\":$CAL_A}" 0.25 6 4
  cal_row 2026-10-26T10:00:00Z "{\"models\":[\"m-a\"],\"model_graded\":true,\"graders\":$CAL_A}" 0.5 17 14
  cal_row 2026-10-26T11:00:00Z "{\"models\":[\"m-b\"],\"model_graded\":true,\"graders\":$CAL_B}" 0.3333 7 5
} > "$E"

K="$TMP/critics.json"
printf '{"panel":[{"slug":"beta","mode":"hard","required":true},{"slug":"delta","model":"m9","mode":"hard","required":false},{"slug":"epsilon","model":"m7","mode":"advisory","required":false},{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}]}\n' > "$K"

OUT="$TMP/data.json"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$OUT" > "$TMP/data.out" 2> "$TMP/data.err"; rc=$?
eq "data: exit 0" "$rc" "0"

eq "pooled: precision to one decimal" "$(jget "$OUT" review/pooled/precision_pct)" "88.3"
eq "pooled: Wilson low" "$(jget "$OUT" review/pooled/wilson/lo)" "77.8"
eq "pooled: Wilson high" "$(jget "$OUT" review/pooled/wilson/hi)" "94.2"
eq "pooled: n is the ruled findings" "$(jget "$OUT" review/pooled/n)" "60"
eq "pooled: findings raised" "$(jget "$OUT" review/pooled/findings)" "62"
eq "pooled: PRs" "$(jget "$OUT" review/pooled/prs)" "7"
eq "alpha: precision" "$(jget "$OUT" review/critics/alpha/precision_pct)" "80.0"
eq "alpha: Wilson low" "$(jget "$OUT" review/critics/alpha/wilson/lo)" "49.0"
eq "alpha: Wilson high" "$(jget "$OUT" review/critics/alpha/wilson/hi)" "94.3"
eq "alpha: fixed counts as agreed" "$(jget "$OUT" review/critics/alpha/agreed)" "8"
eq "alpha: unadjudicated stays out of n" "$(jget "$OUT" review/critics/alpha/n)" "10"
eq "beta: precision" "$(jget "$OUT" review/critics/beta/precision_pct)" "90.0"
eq "beta: Wilson low" "$(jget "$OUT" review/critics/beta/wilson/lo)" "78.6"
eq "beta: Wilson high" "$(jget "$OUT" review/critics/beta/wilson/hi)" "95.7"
eq "pooled: bootstrap interval sits beside Wilson" "$(python3 -I -c 'import json,sys
b=json.load(open(sys.argv[1]))["review"]["pooled"]["bootstrap"]
print(b is not None and 0 <= b["lo"] <= b["hi"] <= 100)' "$OUT")" "True"
eq "meta: as-of date" "$(jget "$OUT" review/as_of)" "2026-10-25"

CS="$(CR_LEDGER="$L" bash "$HERE/../handover/cr-scores.sh" 2>/dev/null)"; cs_rc=$?
eq "parity: cr-scores.sh exits 0 on the fixture ledger" "$cs_rc" "0"
a_row="$(printf '%s\n' "$CS" | awk '$1 == "alpha" { print $2, $3; exit }')"
b_row="$(printf '%s\n' "$CS" | awk '$1 == "beta" { print $2, $3; exit }')"
eq "parity: alpha total and agreed% match cr-scores.sh" "$a_row" "12 67%"
eq "parity: beta total and agreed% match cr-scores.sh" "$b_row" "50 90%"
eq "parity: generator alpha findings" "$(jget "$OUT" review/critics/alpha/findings)" "12"
eq "parity: generator alpha agreed share" "$(python3 -I -c 'import json,sys
c=json.load(open(sys.argv[1]))["review"]["critics"]["alpha"]
print(str(round(100*c["agreed"]/c["findings"]))+"%")' "$OUT")" "67%"

eq "cache: read ratio" "$(jget "$OUT" cache/read_ratio_pct)" "97.4"
eq "cache: tokens" "$(jget "$OUT" cache/tokens)" "1200000"
eq "cache: sessions" "$(jget "$OUT" cache/sessions)" "10"

eq "pdd: the newest row's share" "$(jget "$OUT" proof_first/pdd/pct)" "10.8"
eq "pdd: Wilson low" "$(jget "$OUT" proof_first/pdd/wilson/lo)" "6.4"
eq "pdd: Wilson high" "$(jget "$OUT" proof_first/pdd/wilson/hi)" "17.7"
eq "pdd: n is the PRs read" "$(jget "$OUT" proof_first/pdd/n)" "120"
eq "pdd: dated by its row" "$(jget "$OUT" proof_first/as_of)" "2026-10-24"
eq "pdd: ticket-first half" "$(jget "$OUT" proof_first/ticket_first/pct)" "19.2"
eq "pdd: red-green half" "$(jget "$OUT" proof_first/red_green/pct)" "57.5"
eq "test-first: version 1 and verdict-less rows stay out of n" "$(jget "$OUT" test_first/n)" "1"
eq "test-first: no share under the floor" "$(jget "$OUT" test_first/pct)" "null"
eq "planted: the panel's catch rate" "$(jget "$OUT" planted/pct)" "75.0"
eq "planted: bugs caught" "$(jget "$OUT" planted/k)" "9"
eq "planted: bugs planted" "$(jget "$OUT" planted/n)" "12"
eq "planted: dated by its row" "$(jget "$OUT" planted/as_of)" "2026-10-24"
eq "calibration: one entry per arm set, newest row each" "$(python3 -I -c 'import json,sys
c=json.load(open(sys.argv[1]))["calibration"]
print(" ".join("%s:%s:%s/%s" % (",".join(e["models"]), e["kappa"], e["agree"], e["n"]) for e in c))' "$OUT")" "m-a:0.5:14/17 m-b:0.3333:5/7"
eq "panel: a panel reviewer is current" "$(jget "$OUT" review/critics/beta/panel)" "beta"
eq "panel: a ledger reviewer outside the panel is history" "$(jget "$OUT" review/critics/alpha/panel)" "null"

R="$TMP/page.md"
python3 -I "$GEN" render --data "$OUT" --out "$R" > "$TMP/render.out" 2> "$TMP/render.err"; rc=$?
eq "render: exit 0" "$rc" "0"
lacks "render: no draft marker" "$(head -5 "$R")" "draft:"
eq "render: bottom line first, then the current setup, then history" \
  "$(grep -E '^## ' "$R" | head -4 | tr '\n' '|')" "## Bottom line|## Current setup|## History and what we learned|## Proof-first share and test-first adherence|"
PROW=$(grep -F '| Does the review panel catch bugs? |' "$R")
has "render: bottom line gives the planted-bug catch as a key-match proxy" "$PROW" "**75.0%**: \`beta\` matched 9 of 12 planted defects on a strict key-match proxy"
has "render: the planted-bug row says CodeRabbit is not in the eval" "$PROW" "CodeRabbit is not in this eval"
has "render: the planted-bug row says the set is hard by design" "$PROW" "most are real review escapes, bugs earlier reviews already missed, so the set is hard by design"
lacks "render: the planted-bug row promises no fresh sweep" "$PROW" "fresh sweep"
has "render: the planted-bug range is a 95% range" "$PROW" "| 95% range "
has "render: planted-bug sample" "$(cat "$R")" "as of 2026-10-24, n = 12 planted bugs in 24 test changes"
has "render: the planted-bug row says the set holds real escapes" "$(grep -F '| **Planted-bug catch** |' "$R")" "The set also holds real review escapes, each with a clean twin."
has "render: bottom line gives the required reviewer's precision" "$(cat "$R")" "| **90.0%** of \`beta\` findings ruled right (recorded dispositions) |"
has "render: bottom line says the pooled figure is not the headline" "$(cat "$R")" "not the all-reviewers pooled figure"
has "render: current setup row with its role" "$(cat "$R")" "| \`beta\` | required: must pass before every merge | **90.0%** | 78.6 to 95.7 |"
has "render: a panel reviewer with no findings yet" "$(cat "$R")" "| \`delta:m9\` | must pass where it runs; skipped on a machine without it | no ruled findings yet |"
has "render: an advisory reviewer never reads as must pass" "$(cat "$R")" "| \`epsilon:m7\` | advisory: its findings print a note and hold no merge until its precision reaches the floor in critics.json | no ruled findings yet |"
has "render: current setup links the options" "$(cat "$R")" "(../configuration.md#review-by-a-second-model)"
has "render: pooled figure under history" "$(grep -F '| All reviewers pooled |' "$R")" "**88.3%**"
has "render: a retired reviewer under the floor is counted out" "$(cat "$R")" "One reviewer with fewer than 30 ruled findings is left out"
has "render: findings out as a table row" "$(cat "$R")" "| Agreed | 53 of 62 |"
has "render: a How to read these numbers block" "$(cat "$R")" "## How to read these numbers"
has "render: the block says who rules" "$(cat "$R")" "The PR author rules"
has "render: the block explains the bootstrap by PR" "$(cat "$R")" "resamples whole PRs"
has "render: the block explains as of" "$(cat "$R")" "**As of**"
CAL_LINE="$(grep -F '| How far can the lane-quality judge be trusted?' "$R" | grep -F 'm-a')"
has "render: the judge calibration line says model-graded" "$CAL_LINE" "model-graded"
has "render: the calibration line names the grader vendors" "$CAL_LINE" "OpenAI and Google, tie-breaker DeepSeek"
has "render: the calibration line gives kappa and agreement" "$CAL_LINE" "**kappa 0.50**: graders agreed on 14 of 17 runs"
has "render: the calibration line is dated with its n" "$CAL_LINE" "as of 2026-10-26, n = 17 runs"
has "render: the stored judge as grader 1 is named by vendor" "$(grep -F '| How far can the lane-quality judge be trusted?' "$R" | grep -F 'm-b')" "Anthropic and Google"
lacks "render: a superseded calibration row is not shown" "$(cat "$R")" "kappa 0.25"
has "render: the block defines model-graded kappa" "$(cat "$R")" "| **Model-graded kappa** |"
has "render: pdd figure" "$(cat "$R")" "**10.8%** of merged PRs were proof-first"
has "render: pdd interval and n" "$(cat "$R")" "| 6.4 to 17.7 | as of 2026-10-24, n = 120 merged PRs |"
has "render: test-first not measured yet" "$(grep -F '| Test-first adherence:' "$R")" "| not measured yet; it needs 30 |"
has "render: the proof-first row carries its display name" "$(cat "$R")" "| Proof-first share (self-reported): both halves below | **10.8%** |"
has "render: the bottom line says self-reported" "$(cat "$R")" "of merged PRs were proof-first (self-reported)"
has "render: the block defines proof-first share (self-reported)" "$(cat "$R")" "| **Proof-first share (self-reported)** |"
has "render: the block says what self-reported means" "$(cat "$R")" "RED and GREEN are words the PR author wrote, not a test run the eval checked"
has "render: the block names the ticket created time as the proxy" "$(cat "$R")" "and was created before the first commit, and whose PR body names RED and then GREEN. The ticket's created time stands in"
has "render: the ticket-first row names the created-time proxy" "$(cat "$R")" "| The ticket had a DoD and a Proof and was created before the first commit | **19.2%** |"
lacks "render: no claim that the sections were written before the first commit" "$(cat "$R")" "Proof written before the first commit"
has "render: the block defines test-first adherence" "$(cat "$R")" "| **Test-first adherence** |"
has "render: the page points at the glossary" "$(cat "$R")" "(../../scripts/eval/README.md#what-each-number-means)"
lacks "render: the old proof-first name is gone" "$(cat "$R")" "Proof first"
lacks "render: the old test-first name is gone" "$(cat "$R")" "Test first"
has "render: test-first says how far from the floor" "$(cat "$R")" "n = 1 session scored under trajectory version 2"
has "render: pdd regenerate moves the cut past the new row" "$(cat "$R")" "with --until and --as-of moved past the new row"
has "render: interval printed" "$(cat "$R")" "77.8 to 94.2"
has "render: date and n under a figure" "$(cat "$R")" "as of 2026-10-25, n = 60"
has "render: cache regenerate saves the probe output" "$(cat "$R")" "1. \`bash scripts/eval/cache-probe.sh first-turn"
has "render: cache regenerate bounds the sample on both ends" "$(cat "$R")" "-newermt <first-day> ! -newermt <day-after-last-day>"
eq "data: generator names scripts/handover/evals-page-gen.py" "$(jget "$OUT" generator)" "scripts/handover/evals-page-gen.py"
has "render: header names scripts/handover/evals-page-gen.py" "$(cat "$R")" "written by \`scripts/handover/evals-page-gen.py\`."
has "render: cache regenerate then feeds the data step" "$(cat "$R")" "2. \`python3 scripts/handover/evals-page-gen.py data --cache-probe cache-probe.txt"
has "render: cache regenerate ends with the render step" "$(cat "$R")" "3. \`python3 scripts/handover/evals-page-gen.py render\`"
lacks "render: old scripts/cr/evals-page-gen.py path is gone" "$(cat "$R")" "scripts/cr/evals-page-gen.py"
has "render: cache figure says cache reads, not tokens omitted from a request" "$(cat "$R")" "were cache reads"
has "render: links the review panel method page" "$(cat "$R")" "(review-panel.md)"
has "render: links the prompt cache method page" "$(cat "$R")" "(../internals/prompt-cache.md)"
eq "render: no bare percentage" "$(bare_pct "$R")" ""

printf 'precision is 50%% overall\n' > "$TMP/bad.md"
eq "checker: a bare percentage is reported" "$(bare_pct "$TMP/bad.md")" "precision is 50% overall"

python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/data2.json" > /dev/null 2>&1
eq "data: byte-stable across runs" "$(cmp -s "$OUT" "$TMP/data2.json" && echo same || echo differ)" "same"

python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$C" --until 2026-10-24T00:00:00Z \
  --cache-scope "three days of sessions" --as-of 2026-10-25 --out "$TMP/cut.json" > /dev/null 2>&1
eq "until: a pdd-share row after the cut is left out" "$(jget "$TMP/cut.json" proof_first/pdd/pct)" "2.5"
has "until: the regenerate command names the cut" "$(jget "$TMP/cut.json" review/command)" "--until 2026-10-24T00:00:00Z"
has "until: the regenerate command names the cache scope" "$(jget "$TMP/cut.json" review/command)" "--cache-scope 'three days of sessions'"

E30="$TMP/eval-runs-30.jsonl"
: > "$E30"
i=0
while [ "$i" -lt 30 ]; do
  if [ "$i" -lt 20 ]; then v=1; else v=0; fi
  traj_row 2026-10-25T03:00:00Z 2 "$v" >> "$E30"
  i=$((i + 1))
done
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E30" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/q1.json" > /dev/null 2>&1
eq "test-first: n over the floor" "$(jget "$TMP/q1.json" test_first/n)" "30"
eq "test-first: share" "$(jget "$TMP/q1.json" test_first/pct)" "66.7"
eq "test-first: Wilson low" "$(jget "$TMP/q1.json" test_first/wilson/lo)" "48.8"
eq "test-first: Wilson high" "$(jget "$TMP/q1.json" test_first/wilson/hi)" "80.8"
python3 -I "$GEN" render --data "$TMP/q1.json" --out "$TMP/q1.md" > /dev/null 2>&1
has "test-first: rendered with its interval" "$(grep -F '| Test-first adherence:' "$TMP/q1.md")" "| **66.7%** | 48.8 to 80.8 |"

L2="$TMP/ledger-bare.jsonl"
cp "$L" "$L2"
i=0
while [ "$i" -lt 30 ]; do
  printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"g%s","head":"h1","model":"gamma","finding_id":"g-%s","severity":"imp","verdict":"agreed","artifact":"diff","perspective":"off","text":"claim g-%s"}\n' "$((i % 3))" "$i" "$i" >> "$L2"
  i=$((i + 1))
done
printf '{"kind":"avail","ts":"2026-10-01T10:00:00Z","branch":"gm","head":"h1","model":"gamma","artifact":"diff","responding_model":"m1"}\n' >> "$L2"
printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"gm","head":"h1","model":"gamma","finding_id":"gm-0","severity":"imp","verdict":"agreed","artifact":"diff","perspective":"off","text":"claim gm-0"}\n' >> "$L2"
i=0
while [ "$i" -lt 30 ]; do
  printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"o%s","head":"h1","model":"coderabbit-outside","finding_id":"o-%s","severity":"sug","verdict":"agreed","artifact":"diff","perspective":"off","text":"claim o-%s"}\n' "$((i % 3))" "$i" "$i" >> "$L2"
  i=$((i + 1))
done
python3 -I "$GEN" data --ledger "$L2" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/bare.json" > /dev/null 2>&1
python3 -I "$GEN" render --data "$TMP/bare.json" --out "$TMP/bare.md" > /dev/null 2>&1
eq "label: the bare slug is kept apart from its named model" "$(jget "$TMP/bare.json" review/critics/gamma/n)" "30"
has "label: a bare slug with a named sibling reads model not recorded" "$(grep -F "| \`gamma\` (model not recorded) |" "$TMP/bare.md")" "**100.0%**"
has "label: one sentence says why those rows exist" "$(cat "$TMP/bare.md")" "names no answering model"
has "label: a slug that never names a model stays bare" "$(cat "$TMP/bare.md")" "| \`beta\` | required"
has "panel: a tag of a reviewer that pins no model sits beside it" "$(cat "$TMP/bare.md")" "| \`coderabbit-outside\` | part of \`coderabbit\`: findings on lines outside the diff | **100.0%** |"
has "panel: two retired reviewers under the floor are counted out" "$(cat "$TMP/bare.md")" "2 reviewers with fewer than 30 ruled findings are left out"

L3="$TMP/ledger-dup.jsonl"
: > "$L3"
dupf() {
  printf '{"kind":"finding","ts":"%s","branch":"%s","head":"%s","model":"%s","finding_id":"%s","severity":"imp","verdict":"%s","artifact":"diff","perspective":"off","file":"a.py","line":"%s","text":"%s"}\n' "$1" "$3" "$4" "$2" "$5" "$8" "$6" "$7" >> "$L3"
}
dupf 2026-10-01T10:00:00Z dup d0 h1 dup-1 10 "- [important]: Off by one in the loop [a.py:10]" agreed
dupf 2026-10-01T11:00:00Z dup d0 h2 dup-2 10 "- [important]: Off by one in the loop [a.py:10]" ""
dupf 2026-10-01T11:00:00Z echo d0 h2 echo-1 10 "- [important]: Off by one in the loop [a.py:10]" disproved
dupf 2026-10-01T10:00:00Z dup d0 h1 dup-3 20 "- [important]: Unquoted path [a.py:20]" disproved
dupf 2026-10-01T10:00:00Z dup d1 h1 dup-4 10 "- [important]: Off by one in the loop [a.py:10]" agreed
python3 -I "$GEN" data --ledger "$L3" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/dup.json" > /dev/null 2>&1; rc=$?
eq "dedup: data exits 0" "$rc" "0"
eq "dedup: a finding raised in two rounds and by two critics counts once in the pool" "$(jget "$TMP/dup.json" review/pooled/findings)" "3"
eq "dedup: the pool's ruled n is the distinct findings" "$(jget "$TMP/dup.json" review/pooled/n)" "3"
eq "dedup: a critic's repeat raise counts once in its row" "$(jget "$TMP/dup.json" review/critics/dup/findings)" "3"
eq "dedup: the later critic's row holds the finding too" "$(jget "$TMP/dup.json" review/critics/echo/findings)" "1"
eq "dedup: the merged finding takes the earliest ruled verdict" "$(jget "$TMP/dup.json" review/pooled/agreed)" "2"
eq "dedup: the same claim on another PR stays a separate finding" "$(jget "$TMP/dup.json" review/pooled/prs)" "2"

L4="$TMP/ledger-prs.jsonl"
: > "$L4"
for j in 0 1 2; do dupf_line="$(printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"g0","head":"h1","model":"gamma","finding_id":"gamma-r%s","severity":"imp","verdict":"agreed","artifact":"diff","perspective":"off","file":"g.py","line":"%s","text":"ruled claim %s"}' "$j" "$j" "$j")"; printf '%s\n' "$dupf_line" >> "$L4"; done
for j in 1 2 3 4 5; do dupf_line="$(printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"g%s","head":"h1","model":"gamma","finding_id":"gamma-u%s","severity":"imp","verdict":"","artifact":"diff","perspective":"off","file":"g.py","line":"%s","text":"unruled claim %s"}' "$j" "$j" "$j" "$j")"; printf '%s\n' "$dupf_line" >> "$L4"; done
python3 -I "$GEN" data --ledger "$L4" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/prs.json" > /dev/null 2>&1; rc=$?
eq "ruled_prs: data exits 0" "$rc" "0"
eq "ruled_prs: n counts the ruled findings" "$(jget "$TMP/prs.json" review/critics/gamma/n)" "3"
eq "ruled_prs: the sample's PRs are the PRs of the ruled findings" "$(jget "$TMP/prs.json" review/critics/gamma/prs)" "1"
eq "ruled_prs: the pool counts PRs the same way" "$(jget "$TMP/prs.json" review/pooled/prs)" "1"

if command -v zstd >/dev/null 2>&1; then
  S="$TMP/split"; mkdir -p "$S"
  S_ROWS="$(wc -l < "$L" | tr -d ' ')"; S_HALF=$((S_ROWS / 2))
  head -n $((S_HALF + 5)) "$L" | zstd -cq > "$S/ledger.2026-12-archive.jsonl.zst"
  tail -n +$((S_HALF + 1)) "$L" > "$S/ledger.jsonl"
  python3 -I "$GEN" data --ledger "$S/ledger.jsonl" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/split.json" > /dev/null 2>&1; rc=$?
  eq "split: data exits 0" "$rc" "0"
  eq "split: a record in an archive and a live part gives the whole record's figures" "$(cmp -s "$OUT" "$TMP/split.json" && echo same || echo differ)" "same"
  eq "split: no finding of the archived part is lost" "$(jget "$TMP/split.json" review/pooled/findings)" "62"
  printf 'not zstd' > "$S/ledger.2026-12-archive.jsonl.zst"
  python3 -I "$GEN" data --ledger "$S/ledger.jsonl" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/split-bad.json" > /dev/null 2>&1; rc=$?
  eq "split: an unreadable archive is refused, not skipped" "$rc" "2"
  printf '\377\376\n' | zstd -cq > "$S/ledger.2026-12-archive.jsonl.zst"
  python3 -I "$GEN" data --ledger "$S/ledger.jsonl" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/split-bad.json" > /dev/null 2>&1; rc=$?
  eq "split: an archive that holds no text is refused the same way" "$rc" "2"
else
  echo "SKIP split-record rows: zstd not on PATH"
fi

printf 'keep\n' > "$TMP/target.md"
ln -s "$TMP/target.md" "$TMP/link.md"
python3 -I "$GEN" render --data "$OUT" --out "$TMP/link.md" > /dev/null 2>&1; rc=$?
eq "write: rendering over a symlinked output succeeds" "$rc" "0"
eq "write: a symlinked output leaves the link target untouched" "$(cat "$TMP/target.md")" "keep"
if [ -L "$TMP/link.md" ]; then kind="symlink"; else kind="file"; fi
eq "write: the symlink is replaced by a regular file" "$kind" "file"
has "write: the replacement holds the page" "$(cat "$TMP/link.md")" "## How to read these numbers"

python3 -I "$GEN" data --ledger "$TMP/missing.jsonl" --eval-runs "$E" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: a missing ledger is refused" "$rc" "2"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$TMP/missing-runs.jsonl" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: a missing eval-runs ledger is refused" "$rc" "2"
printf 'nothing here\n' > "$TMP/junk.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/junk.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: cache-probe output without a read-ratio is refused" "$rc" "2"
printf 'cache-probe first-turn\nread-ratio: 0.0%% over 0 tokens\nverdict: inconclusive warm=0 cold=0\n' > "$TMP/zero.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/zero.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: a zero-token cache probe is refused" "$rc" "2"
printf 'cache-probe idle-gap (cold expected at gap >= session TTL, warm expected at 60s <= gap < TTL)\nread-ratio: 97.4%% over 1200000 tokens\nverdict: ttl-consistent cold-expected=1 cold-rewrote=1 warm-expected=2 warm-rewrote=0\n' > "$TMP/idle.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/idle.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: an idle-gap probe is refused, first-turn only" "$rc" "2"
printf 'cache-probe idle-gap\nread-ratio: 97.4%% over 1200000 tokens\nverdict: warm-start warm=9 cold=1\n' > "$TMP/idle-warm.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/idle-warm.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: an idle-gap header is refused even with a warm=/cold= verdict line" "$rc" "2"
printf 'cache-probe first-turn\nread-ratio: 1..2%% over 1200000 tokens\nverdict: warm-start warm=9 cold=1\n' > "$TMP/dots.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/dots.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: an unparsable read ratio is refused, not a traceback" "$rc" "2"
printf 'cache-probe first-turn\nread-ratio: 120.0%% over 1200000 tokens\nverdict: warm-start warm=9 cold=1\n' > "$TMP/over.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/over.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: a read ratio above 100 is refused" "$rc" "2"
printf 'cache-probe first-turn\nread-ratio: 97.4%% over 1200000 tokens\n' > "$TMP/noverdict.txt"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --cache-probe "$TMP/noverdict.txt" --as-of 2026-10-25 --out "$TMP/x.json" > /dev/null 2>&1; rc=$?
eq "data: a probe without its verdict line is refused" "$rc" "2"

L3="$TMP/ledger-sources.jsonl"
: > "$L3"
for i in 0 1 2 3; do
  printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"s%s","head":"h1","model":"beta","finding_id":"rec-%s","severity":"imp","verdict":"","artifact":"diff","perspective":"off","text":"claim rec-%s"}\n' "$i" "$i" "$i" >> "$L3"
  if [ "$i" -lt 3 ]; then v=agreed; else v=disproved; fi
  printf '{"kind":"amend","ts":"2026-10-02T10:00:00Z","branch":"s%s","target_head":"h1","finding_id":"rec-%s","artifact":"diff","perspective":"off","set":{"verdict":"%s"},"reason":"r"}\n' "$i" "$i" "$v" >> "$L3"
  printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"t%s","head":"h1","model":"beta","finding_id":"thr-%s","severity":"imp","verdict":"fixed","source":"cr-thread-recorder","artifact":"diff","perspective":"off","text":"claim thr-%s"}\n' "$i" "$i" "$i" >> "$L3"
done
OUT3="$TMP/data-sources.json"
python3 -I "$GEN" data --ledger "$L3" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$OUT3" > /dev/null 2>&1; rc=$?
eq "sources: data exits 0" "$rc" "0"
eq "sources: the figure counts recorded dispositions only" "$(jget "$OUT3" review/critics/beta/precision_pct)" "75.0"
eq "sources: the figure names its verdict source" "$(jget "$OUT3" review/critics/beta/source)" "recorded-disposition"
eq "sources: ruled findings of another source are counted out, by source" "$(jget "$OUT3" review/pooled/left_out)" '{"thread-state-inferred": 4, "unknown": 0}'
python3 -I "$GEN" render --data "$OUT3" --out "$TMP/page-sources.md" > /dev/null 2>&1
has "sources: the precision column names its source" "$(cat "$TMP/page-sources.md")" "| Precision (recorded dispositions) |"
has "sources: the page says what it left out" "$(cat "$TMP/page-sources.md")" "4 ruled findings whose verdict the thread recorder inferred from thread state"
python3 -I - "$OUT3" "$TMP/data-v3.json" <<'PY' || { echo "test-evals-page-gen: writing the v3 data file failed" >&2; exit 1; }
import json, sys
d = json.load(open(sys.argv[1]))
d["v"] = 3
for g in [d["review"]["pooled"]] + list(d["review"]["critics"].values()):
    g.pop("source", None), g.pop("left_out", None)
json.dump(d, open(sys.argv[2], "w"))
PY
python3 -I "$GEN" render --data "$TMP/data-v3.json" --out "$TMP/page-v3.md" > /dev/null 2>&1
has "sources: a data file without the split labels its figures pooled" "$(cat "$TMP/page-v3.md")" "| Precision (all verdict sources pooled) |"
lacks "sources: a pooled figure is never called recorded dispositions" "$(cat "$TMP/page-v3.md")" "(recorded dispositions)"
has "sources: the pooled note says what is counted, in reader terms" "$(cat "$TMP/page-v3.md")" "These figures count every ruling, including ones inferred from review threads; the next data refresh counts only the PR author's own rulings."
lacks "sources: the pooled page names no internal script" "$(cat "$TMP/page-v3.md")" "cr-thread-recorder"

eq "page: committed README is the render of the committed data file" \
  "$(python3 -I "$GEN" render --data "$DATA" --out "$TMP/committed.md" > /dev/null 2>&1; cmp -s "$TMP/committed.md" "$PAGE" && echo same || echo differ)" "same"
eq "page: no bare percentage" "$(bare_pct "$PAGE")" ""
eq "cost: the data file holds both measurement dates" "$(python3 -I -c 'import json,sys
c=json.load(open(sys.argv[1])).get("cost") or {}
print(" ".join("%s:%s..%s:%s" % (m["as_of"], m["window"]["from"], m["window"]["to"], m["per_pr_usd"]) for m in c.get("runs", [])))' "$DATA")" \
  "2026-11-06:2026-10-29..2026-11-05:18.09 2026-11-26:2026-11-18..2026-11-25:35.36"
COST_ROW="$(grep -F '| What does one merged pull request cost? |' "$PAGE")"
has "cost: the bottom line gives both per-PR figures" "$COST_ROW" "**\$35.36** all in (\$22.44 without the T3 Code lane), against \$18.09"
has "cost: the bottom line is dated by both measurements" "$COST_ROW" "as of 2026-11-06, n = 565 merged PRs; as of 2026-11-26, n = 445 merged PRs"
has "cost: the page has its own section" "$(cat "$PAGE")" "## What a merged pull request costs"
has "cost: the worker share sits beside its first value" "$(grep -F '| Worker share |' "$PAGE")" "| 46.7% | 30.2% (47.5% without T3 Code) |"
has "cost: the chief share sits beside its first value" "$(grep -F '| Chief share |' "$PAGE")" "| 28.8% | 17.8% (28.0% without T3 Code) |"
has "cost: the judge share sits beside its first value" "$(grep -F '| Judge share |' "$PAGE")" "| 13.2% | 6.2% (9.8% without T3 Code) |"
has "cost: the reconciliation with cost-state, both measurements" "$(grep -F '| Reconciliation with cost-state |' "$PAGE")" "| 98.2% over 2,561 sessions | 98.77% over 2,768 sessions |"
has "cost: the reconciliation row is sampled in sessions" "$(grep -F '| Reconciliation with cost-state |' "$PAGE")" "| as of 2026-11-06, n = 2,561 sessions; as of 2026-11-26, n = 2,768 sessions |"
has "cost: the window total behind the per-PR figure sits apart from the whole-session total" "$(cat "$PAGE")" "The per-PR figure divides the window total, \$15,735.87. The reconciliation counts those sessions whole, so its totals differ"
has "cost: the page states the list-price basis" "$(cat "$PAGE")" "All money is list price"
has "cost: the page notes the usage store's missing day" "$(cat "$PAGE")" "The usage store misses 2026-11-22"
cp "$DATA" "$TMP/refresh.json"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/refresh.json" > /dev/null 2>&1; rc=$?
eq "cost: a data refresh exits 0" "$rc" "0"
eq "cost: a data refresh keeps the cost section" "$(jget "$TMP/refresh.json" cost)" "$(jget "$DATA" cost)"
eq "cost: a refresh still rewrites the ledger sections" "$(jget "$TMP/refresh.json" review/pooled/n)" "60"
eq "cost: a data file without a cost section renders no cost section" "$(grep -c 'merged pull request cost' "$R")" "0"
printf 'not json\n' > "$TMP/broken.json"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/broken.json" > /dev/null 2>&1; rc=$?
eq "cost: an unreadable output file is refused, not overwritten" "$rc:$(cat "$TMP/broken.json")" "2:not json"
eq "page: this suite runs in PR CI, so a hand edit of the page fails the PR" \
  "$(awk -F'\t' '$1 == "scripts/cr/test-evals-page-gen.sh" { print $2 " " $3 }' "$ROOT/scripts/ci/suite-tiers.tsv")" "pr static-gate"
lacks "page: no draft marker" "$(head -5 "$PAGE")" "draft:"
eq "page: on the site allowlist" "$(grep -cx 'evals/README.md' "$ROOT/site/allowlist.txt")" "1"
eq "page: in the site nav" "$(grep -cF "slug: 'evals' }" "$ROOT/site/astro.config.mjs")" "1"
E2="$TMP/eval-runs-rev.jsonl"
python3 -I - "$ROOT/scripts/eval/lib" "$E" "$E2" <<'PY' || { echo "test-evals-page-gen: writing the revision ledger failed" >&2; exit 1; }
import json, sys
sys.path.insert(0, sys.argv[1])
import eval_runs
rows = [json.loads(l) for l in open(sys.argv[2]) if l.strip()]
src = [r for r in rows if r["eval"] == "review-panel"][0]
newer = eval_runs.make_row("review-panel", "fixture", {"critics": ["beta"]},
                           {"panel.recall": 0.5, "defects": 12, "cases": 24}, run_id="newer-exec", gitsha="0" * 40,
                           meta={"execution_id": "x-newer"})
newer["ts"] = "2026-10-25T01:00:00Z"
rescore = eval_runs.make_row("review-panel", "fixture", {"critics": ["beta"]},
                             {"panel.recall": 0.9, "defects": 12, "cases": 24}, run_id=src["run_id"] + "~rescore",
                             gitsha="0" * 40, meta={"supersedes_run_id": src["run_id"]})
rescore["ts"] = "2026-10-25T02:00:00Z"
open(sys.argv[3], "w").write("".join(json.dumps(r) + "\n" for r in rows + [newer, rescore]))
PY
OUT2="$TMP/data-rev.json"
python3 -I "$GEN" data --ledger "$L" --eval-runs "$E2" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$OUT2" > "$TMP/data2.out" 2> "$TMP/data2.err"; rc=$?
eq "revision_not_prev_run: data exits 0" "$rc" "0"
eq "revision_not_prev_run: the newest planted row is the newer execution, not the late rescore" "$(jget "$OUT2" planted/pct)" "50.0"
eq "revision_not_prev_run: dated by the newer execution" "$(jget "$OUT2" planted/as_of)" "2026-10-25"

LT="$TMP/ledger-ticket-slug.jsonl"
TSLUG="him""mel-123-spec"
cp "$L" "$LT"
printf '{"kind":"finding","ts":"2026-10-01T10:00:00Z","branch":"t1","head":"h1","model":"%s","finding_id":"t-1","severity":"imp","verdict":"agreed","artifact":"diff","perspective":"off","text":"claim t1"}\n' "$TSLUG" >> "$LT"
python3 -I "$GEN" data --ledger "$LT" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/tkt.json" > /dev/null 2>&1
eq "ticket slug: the data file does not list the ticket-named reviewer" "$(grep -c -- "$TSLUG" "$TMP/tkt.json")" "0"
eq "ticket slug: it is counted as unranked" "$(jget "$TMP/tkt.json" review/unranked)" "1"
python3 -I "$GEN" render --data "$TMP/tkt.json" --out "$TMP/tkt.md" > /dev/null 2>&1
python3 -I "$GEN" render --data "$OUT" --out "$TMP/tkt-base.md" > /dev/null 2>&1
left_out() { sed 's/One reviewer with/1 reviewers with/' "$1" | grep -oE '[0-9]+ reviewers with fewer than 30' | grep -oE '^[0-9]+'; }
eq "ticket slug: the page counts it among the reviewers left out" "$(left_out "$TMP/tkt.md")" "$(( $(left_out "$TMP/tkt-base.md") + 1 ))"

KLIVE="$ROOT/scripts/handover/critics.json"
python3 -I "$GEN" check --data "$DATA" --critics "$KLIVE" --readme "$ROOT/README.md" --page "$PAGE" > "$TMP/check-live.out" 2> "$TMP/check-live.err"; rc=$?
eq "check: the committed data file and README match the live critics.json" "$rc" "0"
python3 - "$KLIVE" "$TMP/critics-repin.json" "$TMP/critics-added.json" <<'PY'
import json, sys
k = json.load(open(sys.argv[1]))
k["panel"][0]["model"] = "gpt-0-drift"
json.dump(k, open(sys.argv[2], "w"))
k = json.load(open(sys.argv[1]))
k["panel"].append({"slug": "claude", "model": "claude-opus-5-5", "provider": "claude-subscription", "mode": "advisory"})
json.dump(k, open(sys.argv[3], "w"))
PY
python3 -I "$GEN" check --data "$DATA" --critics "$TMP/critics-repin.json" --readme "$ROOT/README.md" > /dev/null 2> "$TMP/check-repin.err"; rc=$?
eq "check: a re-pinned required reviewer fails (RED)" "$rc" "1"
has "check: the failure names the drift" "$(cat "$TMP/check-repin.err")" "drift:"
python3 -I "$GEN" check --data "$DATA" --critics "$TMP/critics-added.json" --readme "$ROOT/README.md" > /dev/null 2>&1; rc=$?
eq "check: an added panel reviewer fails (RED)" "$rc" "1"
REQ="$(python3 -I -c 'import json,sys
p = json.load(open(sys.argv[1]))["panel"][0]
print(p["slug"] + ":" + p["model"])' "$KLIVE")"
sed "s/\`$REQ\`/\`codex:gpt-0-retired\`/" "$ROOT/README.md" > "$TMP/readme-stale.md"
python3 -I "$GEN" check --data "$DATA" --critics "$KLIVE" --readme "$TMP/readme-stale.md" > /dev/null 2> "$TMP/check-readme.err"; rc=$?
eq "check: a README naming a retired required reviewer fails (RED)" "$rc" "1"
has "check: the README failure names the readme" "$(cat "$TMP/check-readme.err")" "readme-stale.md"
sed 's/codex:gpt-6.2-sol/codex:gpt-0-retired/' "$PAGE" > "$TMP/page-stale.md"
python3 -I "$GEN" check --data "$DATA" --critics "$KLIVE" --readme "$ROOT/README.md" --page "$TMP/page-stale.md" > /dev/null 2> "$TMP/check-page.err"; rc=$?
eq "check: a page that is not the render of the data fails (RED)" "$rc" "1"
has "check: the page failure names the page" "$(cat "$TMP/check-page.err")" "page-stale.md"
python3 -I "$GEN" check --data "$DATA" --critics "$TMP/none.json" --readme "$ROOT/README.md" > /dev/null 2>&1; rc=$?
eq "check: an unreadable critics file is refused, not passed" "$rc" "2"

figs="$(grep -oE '\*\*[0-9][0-9.]*%\*\*' "$PAGE" | tr -d '*%' | sort -u)"
has "no typed figure: the page has headline figures to check" "$figs" "."
for lit in $figs; do
  eq "no typed figure: '$lit' absent from the generator" "$(grep -cF -- "$lit" "$GEN")" "0"
done

python3 -I "$OLD_GEN" data --ledger "$L" --eval-runs "$E" --critics "$K" --cache-probe "$C" --as-of 2026-10-25 --out "$TMP/old-data.json" > /dev/null 2>&1; rc=$?
eq "forwarder: old path data exits 0" "$rc" "0"
eq "forwarder: old path data matches new path byte-for-byte" "$(cmp -s "$OUT" "$TMP/old-data.json" && echo same || echo differ)" "same"
python3 -I "$OLD_GEN" render --data "$TMP/old-data.json" --out "$TMP/old-page.md" > /dev/null 2>&1; rc=$?
eq "forwarder: old path render exits 0" "$rc" "0"
eq "forwarder: old path render matches new path byte-for-byte" "$(cmp -s "$R" "$TMP/old-page.md" && echo same || echo differ)" "same"
python3 -I "$OLD_GEN" check --data "$DATA" --critics "$KLIVE" --readme "$ROOT/README.md" --page "$PAGE" > /dev/null 2>&1; rc=$?
eq "forwarder: old path check exits 0" "$rc" "0"

mkdir -p "$TMP/fwd/real/scripts/cr" "$TMP/fwd/real/scripts/handover"
cp "$OLD_GEN" "$TMP/fwd/real/scripts/cr/evals-page-gen.py"
cat > "$TMP/fwd/real/scripts/handover/evals-page-gen.py" <<'PY'
#!/usr/bin/env python3
import sys
SENTINEL_ATTR = "from-handover"
if __name__ == "__main__":
    print("sentinel-forwarded:" + " ".join(sys.argv[1:]))
    sys.exit(17)
PY
chmod +x "$TMP/fwd/real/scripts/handover/evals-page-gen.py"
out_fwd="$(python3 -I "$TMP/fwd/real/scripts/cr/evals-page-gen.py" --probe one 2>&1)"; rc_fwd=$?
eq "forwarder: old path forwards exit code to ../handover/evals-page-gen.py" "$rc_fwd" "17"
has "forwarder: old path forwards arguments to ../handover/evals-page-gen.py" "$out_fwd" "sentinel-forwarded:--probe one"
ln -s "$TMP/fwd/real/scripts/cr" "$TMP/fwd/linked-cr"
out_sym="$(python3 -I "$TMP/fwd/linked-cr/evals-page-gen.py" --sym two 2>&1)"; rc_sym=$?
eq "forwarder: symlinked scripts/cr forwards exit code" "$rc_sym" "17"
has "forwarder: symlinked scripts/cr forwards arguments" "$out_sym" "sentinel-forwarded:--sym two"
attr_fwd="$(python3 -I -c 'import runpy, sys; print(runpy.run_path(sys.argv[1]).get("SENTINEL_ATTR", ""))' "$TMP/fwd/real/scripts/cr/evals-page-gen.py" 2>&1)"; rc_attr=$?
eq "forwarder: runpy.run_path re-exports moved module attributes" "$rc_attr:$attr_fwd" "0:from-handover"

mkdir -p "$TMP/fwd-esc/real/scripts/cr" "$TMP/fwd-esc/real/scripts/handover"
cp "$OLD_GEN" "$TMP/fwd-esc/real/scripts/cr/evals-page-gen.py"
printf 'print("escaped")\n' > "$TMP/fwd-esc/outside.py"
ln -s "$TMP/fwd-esc/outside.py" "$TMP/fwd-esc/real/scripts/handover/evals-page-gen.py"
out_esc="$(python3 -I "$TMP/fwd-esc/real/scripts/cr/evals-page-gen.py" --help 2>&1)"; rc_esc=$?
eq "forwarder: symlink escape outside scripts/handover is refused" "$([ "$rc_esc" -ne 0 ] && echo refused || echo ran)" "refused"
lacks "forwarder: symlink escape target never runs" "$out_esc" "escaped"

echo "evals-page-gen: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
