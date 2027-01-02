#!/usr/bin/env bash
# scripts/eval/test-eval-runs.sh - suite for the eval-runs ledger writer
# (scripts/eval/lib/eval_runs.py) and eval-compare.
# Fixture ledgers only: no eval runs, no model calls, no live ledger.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/lib/eval_runs.py"
CMP="$HERE/eval-compare"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/eval-runs-test.XXXXXX")" || { echo "test-eval-runs: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/never.jsonl"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

command -v python3 >/dev/null 2>&1 || { echo "SKIP test-eval-runs: python3 not on PATH"; exit 0; }

field() { python3 -c 'import json,sys; r=[json.loads(l) for l in open(sys.argv[1]) if l.strip()][int(sys.argv[2])]
v=r
for k in sys.argv[3].split("."): v=v[k] if isinstance(v,dict) else None
print(json.dumps(v) if isinstance(v,(dict,list,bool)) or v is None else v)' "$@"; }

L="$TMP/w.jsonl"
out=$(python3 "$LIB" append --ledger "$L" --eval demo --source scripts/eval/test-eval-runs.sh \
  --config-json '{"b":2,"a":1}' --metrics-json '{"score":0.5,"gap":null}' --n 4 --model m1 --lane native \
  --ci-json '{"score":{"lo":0.4,"hi":0.6}}' --artifact /x/y 2>&1); rc=$?
eq "append: exit 0" "$rc" "0"
eq "append: one row" "$(grep -c . "$L" 2>/dev/null)" "1"
row_keys=$(python3 -I -S -c 'import json,sys
for key in json.loads(open(sys.argv[1]).readline()): print(json.dumps(key))' "$L")
for k in v ts host source kind run_id eval gitsha confighash config model lane n metrics ci artifact status; do
  if grep -Fxq "\"$k\"" <<<"$row_keys"; then pass "append: row carries $k"; else fail "append: row lacks $k"; fi
done
eq "append: kind" "$(field "$L" 0 kind)" "eval-run"
eq "append: v" "$(field "$L" 0 v)" "1"
eq "append: gitsha is this checkout's HEAD" "$(field "$L" 0 gitsha)" "$(git -C "$HERE" rev-parse HEAD)"
h1="$(field "$L" 0 confighash)"
python3 "$LIB" append --ledger "$L" --eval demo --source s --config-json '{"a":1,"b":2}' --metrics-json '{"score":0.5}' >/dev/null 2>&1
eq "append: confighash ignores key order" "$(field "$L" 1 confighash)" "$h1"
python3 "$LIB" append --ledger "$L" --eval demo --source s --config-json '{"a":1,"b":3}' --metrics-json '{"score":0.5}' >/dev/null 2>&1
if [ "$(field "$L" 2 confighash)" != "$h1" ]; then pass "append: confighash changes with config"; else fail "append: confighash did not change"; fi
out=$(python3 "$LIB" validate "$L" 2>&1); rc=$?
eq "validate: the written rows are valid" "$rc" "0"

mkdir -p "$TMP/cli/versions" "$TMP/cli/bin"
printf '#!/bin/sh\nexit 0\n' >"$TMP/cli/versions/9.8.7"; chmod +x "$TMP/cli/versions/9.8.7"
ln -s "$TMP/cli/versions/9.8.7" "$TMP/cli/bin/claude"
LE="$TMP/session.jsonl"
PATH="$TMP/cli/bin:$PATH" CLAUDE_CODE_EFFORT_LEVEL=high python3 "$LIB" append --ledger "$LE" --eval demo --source s \
  --config-json '{}' --metrics-json '{"s":1}' >/dev/null 2>&1
eq "append: meta carries the claude CLI version" "$(field "$LE" 0 meta.cli_version)" "9.8.7"
eq "append: meta carries the session's effort" "$(field "$LE" 0 meta.effort)" "high"
PATH="$TMP/cli/bin:$PATH" CLAUDE_CODE_EFFORT_LEVEL=high python3 "$LIB" append --ledger "$LE" --eval demo --source s \
  --config-json '{}' --metrics-json '{"s":1}' --meta-json '{"effort":"max","cli_version":"1.0.0"}' >/dev/null 2>&1
eq "append: a caller's own effort wins" "$(field "$LE" 1 meta.effort)" "max"
eq "append: a caller's own CLI version wins" "$(field "$LE" 1 meta.cli_version)" "1.0.0"

PATH="$TMP/cli/bin:$PATH" CLAUDE_CODE_EFFORT_LEVEL='' WORKER_SESSION_EFFORT_FLAG=medium python3 "$LIB" append --ledger "$LE" --eval demo --source s \
  --config-json '{}' --metrics-json '{"s":1}' >/dev/null 2>&1
eq "append: an empty effort variable records the launch flag's effort" "$(field "$LE" 2 meta.effort)" "medium"

L2="$TMP/bad.jsonl"
python3 "$LIB" append --ledger "$L2" --eval demo --source s --config-json '{}' --metrics-json '{"score":"high"}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: a non-numeric metric is refused"; else fail "append: a non-numeric metric was accepted"; fi
python3 "$LIB" append --ledger "$L2" --eval demo --source s --config-json '{}' --metrics-json '{"s":1}' --ci-json '{"s":{"lo":2,"hi":1}}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: an inverted CI is refused"; else fail "append: an inverted CI was accepted"; fi
python3 "$LIB" append --ledger "$L2" --eval "" --source s --config-json '{}' --metrics-json '{"s":1}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: an empty eval id is refused"; else fail "append: an empty eval id was accepted"; fi
python3 "$LIB" append --ledger "$L2" --eval demo --source s --config-json '{}' --metrics-json '{"s":NaN}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: a NaN metric is refused"; else fail "append: a NaN metric was accepted"; fi
python3 "$LIB" append --ledger "$L2" --eval demo --source s --config-json '{}' --metrics-json '{"s":1}' --ci-json '{"s":{"lo":-Infinity,"hi":1}}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: an infinite CI bound is refused"; else fail "append: an infinite CI bound was accepted"; fi
python3 "$LIB" append --ledger "$L2" --eval demo --source s --config-json '{}' --metrics-json '{"s":1}' --cases-json '{"q1":{"s":NaN}}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "append: a NaN case metric is refused"; else fail "append: a NaN case metric was accepted"; fi
if [ ! -s "$L2" ]; then pass "append: refusals wrote nothing"; else fail "append: a refused row landed"; fi
echo '{"v":1,"kind":"eval-run"}' >"$TMP/broken.jsonl"
python3 "$LIB" validate "$TMP/broken.jsonl" >/dev/null 2>&1; rc=$?
eq "validate: a row missing fields fails" "$rc" "1"

HIMMEL_EVAL_RUNS_LEDGER="$TMP/env.jsonl" python3 "$LIB" append --eval demo --source s --config-json '{}' --metrics-json '{"s":1}' >/dev/null 2>&1
eq "append: HIMMEL_EVAL_RUNS_LEDGER is the default path" "$(grep -c . "$TMP/env.jsonl" 2>/dev/null)" "1"

row() { python3 "$LIB" append --ledger "$1" --eval "$2" --run-id "$3" --source s --config-json "$4" --metrics-json "$5" \
  ${6:+--ci-json "$6"} ${7:+--status "$7"} >/dev/null 2>&1 || fail "fixture row $3 not written"; }
TH="$TMP/thresholds.json"
cat >"$TH" <<'EOF'
{
  "qmd-quality": {
    "*.mrr": {"higher_is_better": true, "band": 0.05},
    "*.median_ms": {"higher_is_better": false, "band_rel": 0.5}
  },
  "civ": {"acc": {"higher_is_better": true, "band": 0.5}}
}
EOF
C='{"modes":"hybrid"}'
Q="$TMP/q.jsonl"
row "$Q" qmd-quality r1 "$C" '{"hybrid.mrr":0.80,"hybrid.median_ms":100}'
row "$Q" qmd-quality r2 "$C" '{"hybrid.mrr":0.80,"hybrid.median_ms":100}'
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" 2>&1); rc=$?
eq "compare: an unchanged run exits 0" "$rc" "0"
has "compare: names the baseline run" "$out" "r1"
has "compare: prints the metric" "$out" "hybrid.mrr"

row "$Q" qmd-quality r3 "$C" '{"hybrid.mrr":0.60,"hybrid.median_ms":100}'
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a seeded MRR regression exits 1" "$rc" "1"
has "compare: the regression is named" "$out" "REGRESSION"
has "compare: the delta is printed" "$out" "-0.2"

row "$Q" qmd-quality r4 "$C" '{"hybrid.mrr":0.58,"hybrid.median_ms":100}'
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a drop inside the band exits 0" "$rc" "0"

out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" --baseline r1 2>&1); rc=$?
eq "compare: --baseline picks that run (0.80 to 0.58 regresses)" "$rc" "1"
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" --best-of 3 2>&1); rc=$?
eq "compare: --best-of 3 compares to the best of the last 3 (0.80)" "$rc" "1"
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" --best-of 1 2>&1); rc=$?
eq "compare: --best-of 1 is the previous run (0.60, inside the band)" "$rc" "0"
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" --baseline nope 2>&1); rc=$?
eq "compare: an unknown --baseline is exit 3" "$rc" "3"
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" --baseline r4 2>&1); rc=$?
eq "compare: the candidate as its own --baseline is refused (exit 2)" "$rc" "2"
has "compare: names the self-baseline" "$out" "own baseline"

row "$Q" qmd-quality r5 "$C" '{"hybrid.mrr":0.58,"hybrid.median_ms":200}'
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a lower-is-better metric rising past its relative band exits 1" "$rc" "1"
has "compare: latency named as the regression" "$out" "hybrid.median_ms"

row "$Q" qmd-quality r6 '{"modes":"lex"}' '{"lex.mrr":0.1}'
out=$(python3 "$CMP" qmd-quality --ledger "$Q" --thresholds "$TH" 2>&1); rc=$?
eq "compare: no run of the same config is exit 3 (no baseline)" "$rc" "3"
has "compare: says there is no baseline" "$out" "no baseline"

P="$TMP/p.jsonl"
row "$P" qmd-quality p1 "$C" '{"hybrid.mrr":0.99}' "" partial
row "$P" qmd-quality p2 "$C" '{"hybrid.mrr":0.70}'
out=$(python3 "$CMP" qmd-quality --ledger "$P" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a partial run is skipped as a baseline" "$rc" "3"

G="$TMP/garbage.jsonl"
row "$G" civ g1 '{}' '{"acc":0.80}'
echo '{"eval":"civ","torn' >>"$G"
row "$G" civ g2 '{}' '{"acc":0.80}'
out=$(python3 "$CMP" civ --ledger "$G" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a malformed line before the candidate is skipped" "$rc" "0"
echo '{"eval":"civ","torn' >>"$G"
out=$(python3 "$CMP" civ --ledger "$G" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a malformed line after the candidate is exit 3" "$rc" "3"
has "compare: says a newer line is unreadable" "$out" "malformed"
out=$(python3 "$CMP" qmd-quality --ledger "$P" --thresholds "$TH" --baseline p1 2>&1); rc=$?
eq "compare: a named partial baseline is refused" "$rc" "3"
has "compare: says the named baseline is not ok" "$out" "partial"

V="$TMP/ci.jsonl"
row "$V" civ c1 '{}' '{"acc":0.80}' '{"acc":{"lo":0.75,"hi":0.85}}'
row "$V" civ c2 '{}' '{"acc":0.70}'
out=$(python3 "$CMP" civ --ledger "$V" --thresholds "$TH" 2>&1); rc=$?
eq "compare: below the baseline's CI lower bound exits 1 (band 0.5 ignored)" "$rc" "1"
row "$V" civ c3 '{}' '{"acc":0.78}'
out=$(python3 "$CMP" civ --ledger "$V" --thresholds "$TH" --baseline c1 2>&1); rc=$?
eq "compare: inside the baseline's CI exits 0" "$rc" "0"

cat >"$TMP/paired-th.json" <<'EOF'
{"pv": {"acc": {"higher_is_better": true, "band": 1.0}, "_cases": {"hit": {"higher_is_better": true}}},
 "hr": {"acc": {"higher_is_better": true, "band": 0.1}, "cost_usd": {"higher_is_better": false, "band_rel": 0.5},
        "_headroom": {"metric": "acc", "at": 0.95, "target": ["cost_usd", "wall_s"]}}}
EOF
cases12() { python3 -c 'import json,sys; m=int(sys.argv[1]); print(json.dumps({"c%02d" % i: {"hit": 0 if i < m else 1} for i in range(12)}))' "$1"; }
prow() { python3 "$LIB" append --ledger "$1" --eval pv --run-id "$2" --source s --config-json '{}' --metrics-json '{"acc":0.9}' \
  --cases-json "$(cases12 "$3")" >/dev/null 2>&1 || fail "fixture row $2 not written"; }
PV="$TMP/pv.jsonl"
prow "$PV" pv1 0
prow "$PV" pv2 0
out=$(python3 "$CMP" pv --ledger "$PV" --thresholds "$TMP/paired-th.json" 2>&1); rc=$?
eq "paired: identical per-case results exit 0" "$rc" "0"
has "paired: the per-case metric is compared paired" "$out" "paired hit"
has "paired: the detection floor is stated (2.8 x 1 / sqrt 12: a -1..+1 difference spreads at most 1)" "$out" "detection floor ±0.808"
prow "$PV" pv3 1
out=$(python3 "$CMP" pv --ledger "$PV" --thresholds "$TMP/paired-th.json" 2>&1); rc=$?
eq "paired: one case of 12 flipping is inside the floor (exit 0)" "$rc" "0"
prow "$PV" pv4 6
out=$(python3 "$CMP" pv --ledger "$PV" --thresholds "$TMP/paired-th.json" --baseline pv2 2>&1); rc=$?
eq "paired: 6 of 12 cases lost is a regression the run-level band misses (exit 1)" "$rc" "1"
has "paired: the paired regression is named" "$out" "REGRESSION"
casesn() { python3 -c 'import json,sys; print(json.dumps({"c%02d" % i: {"hit": int(sys.argv[2])} for i in range(int(sys.argv[1]))}))' "$1" "$2"; }
zrow() { python3 "$LIB" append --ledger "$1" --eval pv --run-id "$2" --source s --config-json '{}' --metrics-json '{"acc":0.9}' \
  --cases-json "$(casesn "$3" "$4")" >/dev/null 2>&1 || fail "fixture row $2 not written"; }
Z="$TMP/pz.jsonl"
zrow "$Z" z1 2 1
zrow "$Z" z2 2 0
out=$(python3 "$CMP" pv --ledger "$Z" --thresholds "$TMP/paired-th.json" 2>&1); rc=$?
eq "paired: 2 of 2 cases lost, no spread, is under what a sign test can call (exit 0)" "$rc" "0"
zrow "$Z" z3 6 1
zrow "$Z" z4 6 0
out=$(python3 "$CMP" pv --ledger "$Z" --thresholds "$TMP/paired-th.json" 2>&1); rc=$?
eq "paired: 6 of 6 cases lost, no spread, is a regression (exit 1)" "$rc" "1"
zrow "$Z" z5 12 1
python3 "$LIB" append --ledger "$Z" --eval pv --run-id z6 --source s --config-json '{}' --metrics-json '{"acc":0.9}' \
  --cases-json "$(python3 -c 'import json; print(json.dumps({"c%02d" % i: {"hit": 0 if i < 4 else 1} for i in range(12)}))')" >/dev/null 2>&1 || fail "fixture row z6 not written"
out=$(python3 "$CMP" pv --ledger "$Z" --thresholds "$TMP/paired-th.json" 2>&1); rc=$?
eq "paired: 4 losses and 8 ties is p=0.125 on an exact sign test, not a regression (exit 0)" "$rc" "0"
cat >"$TMP/paired-cost.json" <<'EOF'
{"pc": {"_cases": {"cost": {"higher_is_better": false}}}}
EOF
crow() { python3 "$LIB" append --ledger "$1" --eval pc --run-id "$2" --source s --config-json '{}' --metrics-json '{"acc":0.9}' \
  --cases-json "{\"a\":{\"cost\":$3},\"b\":{\"cost\":$3}}" >/dev/null 2>&1 || fail "fixture row $2 not written"; }
C="$TMP/pc.jsonl"
crow "$C" k1 2.5
crow "$C" k2 2.5
out=$(python3 "$CMP" pc --ledger "$C" --thresholds "$TMP/paired-cost.json" 2>&1); rc=$?
has "paired: a continuous metric with no spread states its floor is unestimated" "$out" "detection floor unestimated"
eq "paired: an unchanged continuous metric exits 0" "$rc" "0"

cat >"$TMP/same-th.json" <<'EOF'
{"sk": {"pass_at_k": {"higher_is_better": true, "band": 0.15, "same": "pass_k"}, "acc": {"higher_is_better": true, "band": 0.1},
        "_cases": {"pass_pow_k": {"higher_is_better": true, "same": "pass_k"}}}}
EOF
skrow() { python3 "$LIB" append --ledger "$1" --eval sk --run-id "$2" --source s --config-json '{}' \
  --metrics-json "{\"acc\":0.9,\"pass_k\":$3,\"pass_at_k\":$4}" \
  --cases-json "$(python3 -c 'import json,sys; print(json.dumps({"c%02d" % i: {"pass_pow_k": float(sys.argv[1])} for i in range(8)}))' "$4")" \
  >/dev/null 2>&1 || fail "fixture row $2 not written"; }
SK="$TMP/sk.jsonl"
skrow "$SK" s1 3 1.0
skrow "$SK" s2 1 0.5
out=$(python3 "$CMP" sk --ledger "$SK" --thresholds "$TMP/same-th.json" 2>&1); rc=$?
eq "same: pass@k at k=3 vs k=1 is not compared, so no regression (exit 0)" "$rc" "0"
has "same: the line says why" "$out" "pass_k 3 vs 1: not comparable"
has "same: the paired case metric is skipped the same way" "$out" "paired pass_pow_k: pass_k 3 vs 1: not comparable"
skrow "$SK" s3 1 0.2
out=$(python3 "$CMP" sk --ledger "$SK" --thresholds "$TMP/same-th.json" 2>&1); rc=$?
eq "same: at the same k a pass@k drop still gates (exit 1)" "$rc" "1"
out=$(python3 "$CMP" sk --ledger "$SK" --thresholds "$TMP/same-th.json" --best-of 3 2>&1); rc=$?
eq "same: --best-of picks the best row at the candidate's k, so the drop gates (exit 1)" "$rc" "1"
has "same: --best-of compares against 0.5, not the k=3 row's 1.0" "$out" "pass_at_k                             0.5"
NK="$TMP/nk.jsonl"
python3 "$LIB" append --ledger "$NK" --eval sk --run-id n1 --source s --config-json '{}' --metrics-json '{"acc":0.9,"pass_at_k":1.0}' >/dev/null 2>&1 || fail "fixture row n1 not written"
python3 "$LIB" append --ledger "$NK" --eval sk --run-id n2 --source s --config-json '{}' --metrics-json '{"acc":0.9,"pass_at_k":0.2}' >/dev/null 2>&1 || fail "fixture row n2 not written"
out=$(python3 "$CMP" sk --ledger "$NK" --thresholds "$TMP/same-th.json" 2>&1); rc=$?
eq "same: rows that both lack pass_k are not compared (exit 0)" "$rc" "0"
has "same: a missing k says so" "$out" "pass_k missing vs missing: not comparable"

HR="$TMP/hr.jsonl"
row "$HR" hr h1 '{}' '{"acc":0.97,"cost_usd":2}'
row "$HR" hr h2 '{}' '{"acc":0.97,"cost_usd":2}'
out=$(python3 "$CMP" hr --ledger "$HR" --thresholds "$TMP/paired-th.json" 2>&1)
has "headroom: a 0.97 baseline points the comparison at cost or latency" "$out" "HEADROOM: baseline acc 0.97 is at or above 0.95"
has "headroom: names the metrics to compare on" "$out" "cost_usd, wall_s"
row "$HR" hr h3 '{}' '{"acc":0.80,"cost_usd":2}'
row "$HR" hr h4 '{}' '{"acc":0.80,"cost_usd":2}'
out=$(python3 "$CMP" hr --ledger "$HR" --thresholds "$TMP/paired-th.json" 2>&1)
case "$out" in *HEADROOM*) fail "headroom: a 0.80 baseline printed HEADROOM";; *) pass "headroom: a 0.80 baseline has room, no HEADROOM line";; esac

W="$TMP/wi.jsonl"
row "$W" civ w1 '{}' '{"acc":0.80,"x":1}'
row "$W" civ w2 '{}' '{"acc":0.80,"x":0}'
out=$(python3 "$CMP" civ --ledger "$W" --thresholds "$TH" 2>&1); rc=$?
eq "compare: an ungated metric does not fail" "$rc" "0"
has "compare: an ungated metric is marked info" "$out" "info"

U="$TMP/u.jsonl"
row "$U" other u1 '{}' '{"x":1}'
row "$U" other u2 '{}' '{"x":0}'
out=$(python3 "$CMP" other --ledger "$U" --thresholds "$TH" 2>&1); rc=$?
eq "compare: only ungated metrics is exit 3" "$rc" "3"
N="$TMP/null.jsonl"
row "$N" civ n1 '{}' '{"acc":0.80}'
row "$N" civ n2 '{}' '{"acc":null,"x":1}'
out=$(python3 "$CMP" civ --ledger "$N" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a gated metric missing from the candidate is exit 3" "$rc" "3"

row "$W" civ w3 '{}' '{"acc":0.80}' "" partial
out=$(python3 "$CMP" civ --ledger "$W" --thresholds "$TH" 2>&1); rc=$?
eq "compare: a partial candidate is exit 3" "$rc" "3"
has "compare: says the candidate is not ok" "$out" "partial"

out=$(python3 "$CMP" nothing-here --ledger "$U" --thresholds "$TH" 2>&1); rc=$?
eq "compare: no run of the eval at all is exit 3" "$rc" "3"
out=$(python3 "$CMP" --ledger "$U" 2>&1); rc=$?
eq "compare: no eval named is a usage error" "$rc" "2"

O="$TMP/obs.jsonl"
cat >"$TMP/obs-th.json" <<'EOF'
{"leg-trajectory": {"fail_denied": {"higher_is_better": false, "band": 0}}}
EOF
orow() { python3 "$LIB" append --ledger "$O" --eval leg-trajectory --run-id "$1" --source s --config-json '{"digest_v":1}' \
  --metrics-json "$2" --meta-json '{"observational":true,"leg":"N1"}' ${3:+--status "$3"} >/dev/null 2>&1 || fail "fixture row $1 not written"; }
orow s1 '{"fail_denied":1,"verify_before_claim":1}'
orow s2 '{"fail_denied":3,"verify_before_claim":0}'
orow s3 '{"fail_denied":9,"verify_before_claim":null}'
out=$(python3 "$CMP" leg-trajectory --ledger "$O" --thresholds "$TMP/obs-th.json" 2>&1); rc=$?
eq "compare: an observational series is not a pass (exit 3)" "$rc" "3"
has "compare: lists the leg-trajectory series" "$out" "observational series"
has "compare: the series names its runs" "$out" "3 runs"
has "compare: per-metric line for the series" "$out" "fail_denied"
case "$out" in *REGRESSION*|*better*) fail "compare: an observational series printed a verdict: $out";; *) pass "compare: an observational series prints no verdict";; esac
out=$(python3 "$CMP" leg-trajectory --ledger "$O" --thresholds "$TMP/obs-th.json" --baseline s1 2>&1); rc=$?
eq "compare: --baseline on an observational series still gives no verdict" "$rc" "3"
orow s4 '{"fail_denied":2}' partial
out=$(python3 "$CMP" leg-trajectory --ledger "$O" --thresholds "$TMP/obs-th.json" 2>&1); rc=$?
eq "compare: a partial newest observational row still lists the series" "$rc" "3"
has "compare: the series counts ok runs only" "$out" "3 runs"
orow s5 '{"fail_denied":5}'
orow s1 '{"fail_denied":7}'
out=$(python3 "$CMP" leg-trajectory --ledger "$O" --thresholds "$TMP/obs-th.json" 2>&1)
eq "compare: a superseding row for an older run_id becomes the latest" "$(printf '%s\n' "$out" | awk '$1 == "fail_denied" {print $4}')" "7"

O2="$TMP/obs2.jsonl"
orow2() { python3 "$LIB" append --ledger "$O2" --eval leg-trajectory --run-id "$1" --source s --config-json "$2" \
  --metrics-json "$3" --meta-json '{"observational":true,"leg":"N1"}' ${4:+--status "$4"} >/dev/null 2>&1 || fail "fixture row $1 not written"; }
orow2 c1 '{"digest_v":1}' '{"fail_denied":1}'
orow2 c2 '{"digest_v":1}' '{"fail_denied":3}'
orow2 c3 '{"digest_v":2}' '{"fail_denied":9}' partial
out=$(python3 "$CMP" leg-trajectory --ledger "$O2" --thresholds "$TMP/obs-th.json" 2>&1); rc=$?
eq "compare: a partial newest row of another configuration is still exit 3" "$rc" "3"
has "compare: that series is empty" "$out" "0 runs (confighash -)"
case "$out" in *fail_denied*) fail "compare: the older cohort's series was shown: $out";; *) pass "compare: no metric line for the older cohort";; esac
orow2 c4 '{"digest_v":2}' '{"fail_denied":4}'
out=$(python3 "$CMP" leg-trajectory --ledger "$O2" --thresholds "$TMP/obs-th.json" 2>&1); rc=$?
eq "compare: a newest ok row of the new configuration is exit 3" "$rc" "3"
has "compare: lists only the newest row's cohort" "$out" "1 runs"

threshold_keys=$(python3 -I -S -c 'import json,sys
for key in json.load(open(sys.argv[1])): print(json.dumps(key))' "$HERE/eval-compare.json")
for e in lane-quality qmd-quality guard-corpus scrape-bench; do
  if grep -Fxq "\"$e\"" <<<"$threshold_keys"; then pass "thresholds: $e has an entry"; else fail "thresholds: $e has no entry"; fi
done

QO="$TMP/qo"; mkdir -p "$QO"
printf 'mode\tcollection\tn\thit@1\thit@5\tmrr\tmissing\nlex\tALL\t38\t0.711\t0.895\t0.781\t0\nlex\thimmel\t14\t0.714\t0.929\t0.810\t0\nhybrid\tALL\t38\t0.500\t0.700\t0.575\t1\n' >"$QO/scores.tsv"
printf 'mode\tn\tmedian_ms\tp90_ms\nlex\t38\t22\t160\nhybrid\t38\t7203.5\t8857\n' >"$QO/latency.tsv"
printf '{"id":"g1"}\n' >"$TMP/golden.jsonl"
QL="$TMP/qmd.jsonl"
python3 "$LIB" qmd-quality "$QO" --ledger "$QL" --golden "$TMP/golden.jsonl" --modes lex,hybrid --scope all --candidate-limit 40 >/dev/null 2>&1; rc=$?
eq "qmd adapter: exit 0" "$rc" "0"
eq "qmd adapter: lex.mrr" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["metrics"]["lex.mrr"])' "$QL")" "0.781"
eq "qmd adapter: hybrid.median_ms" "$(python3 -c 'import json,sys; print(json.loads(open(sys.argv[1]).readline())["metrics"]["hybrid.median_ms"])' "$QL")" "7203.5"
eq "qmd adapter: n is the query count" "$(field "$QL" 0 n)" "38"
eq "qmd adapter: per-collection rows are not run metrics" "$(python3 -c 'import json,sys; print(any("himmel" in k for k in json.loads(open(sys.argv[1]).readline())["metrics"]))' "$QL")" "False"
if python3 "$LIB" validate "$QL" >/dev/null 2>&1; then pass "qmd adapter: the row is valid"; else fail "qmd adapter: the row is invalid"; fi
python3 "$LIB" qmd-quality "$TMP/empty-dir" --ledger "$QL" --golden "$TMP/golden.jsonl" --modes lex >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "qmd adapter: a dir with no scores.tsv is refused"; else fail "qmd adapter: accepted a dir with no scores.tsv"; fi
mkdir "$TMP/short" && printf 'mode\tcollection\tn\nlex\tALL\n' > "$TMP/short/scores.tsv"
short=$(python3 "$LIB" qmd-quality "$TMP/short" --ledger "$QL" --golden "$TMP/golden.jsonl" --modes lex 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'row 1 has 2 columns, not 3' <<< "$short"; then pass "qmd adapter: a row with a missing column is refused"; else fail "qmd adapter: accepted a row with a missing column"; fi

printf 'corpus-one' >"$TMP/idx1.sqlite"; printf 'corpus-two' >"$TMP/idx2.sqlite"; cp "$TMP/idx1.sqlite" "$TMP/idx1-copy.sqlite"
QI="$TMP/qidx.jsonl"
for ix in idx1 idx2 idx1-copy; do
  python3 "$LIB" qmd-quality "$QO" --ledger "$QI" --golden "$TMP/golden.jsonl" --modes lex,hybrid --index "$TMP/$ix.sqlite" >/dev/null 2>&1
done
h0=$(field "$QI" 0 confighash); h1=$(field "$QI" 1 confighash); h2=$(field "$QI" 2 confighash)
if [ -n "$h0" ] && [ "$h0" != "$h1" ]; then pass "qmd adapter: a different index content changes confighash"; else fail "qmd adapter: confighash ignores the index content ($h0 vs $h1)"; fi
eq "qmd adapter: the same content at another path keeps confighash" "$h2" "$h0"

RP="$TMP/rp"; mkdir -p "$RP"
python3 -I - "$HERE/lib" "$RP" <<'PY' || { echo "test-eval-runs: writing the review-panel ledgers failed" >&2; exit 1; }
import json, os, sys
sys.path.insert(0, sys.argv[1])
import eval_runs
S1, S2 = "a" * 64, "b" * 64
COV = {"scored": 2, "critics": {"codex": {"answer": 2, "protocol-skip": 0, "failure": 0, "inconsistent": 0, "unknown": 0}}}
COV_B = {"scored": 2, "critics": {"codex": {"answer": 1, "protocol-skip": 0, "failure": 1, "inconsistent": 0, "unknown": 0}}}
def row(run_id, ex, scorer, sup=None, cov=COV, hit=1):
    meta = {"execution_id": ex, "scorer_sha256": scorer, "coverage": cov}
    if sup:
        meta["supersedes_run_id"] = sup
    return eval_runs.make_row("review-panel", "s", {"critics": ["codex"]}, {"panel.recall": 0.5}, run_id=run_id,
                              cases={"case-1": {"hit": hit, "defects": 1}, "case-2": {"hit": hit, "defects": 1}},
                              meta=meta, gitsha="0" * 40)
def put(name, rows):
    open(os.path.join(sys.argv[2], name + ".jsonl"), "w").write("".join(json.dumps(r) + "\n" for r in rows))
put("plain", [row("b1", "e1", S1), row("c1", "e2", S1)])
put("rescored", [row("b1", "e1", S1), row("c1", "e2", S1), row("b1~s2", "e1", S2, sup="b1")])
put("rescored-same", [row("b1", "e1", S1), row("c1", "e2", S1), row("b1~s1", "e1", S1, sup="b1")])
put("other-scorer", [row("b1", "e1", S2), row("c1", "e2", S1)])
put("no-scorer", [row("b1", "e1", None), row("c1", "e2", None)])
put("unequal-part", [row("b1", "e1", S1, cov=COV_B), row("c1", "e2", S1)])
put("repeat", [row("b1", "e1", S1), row("c1", "e2", S1), row("c1~s1", "e2", S1, sup="c1")])
PY
rpc() { python3 "$CMP" review-panel --ledger "$RP/$1.jsonl" "${@:2}" 2>&1; }
out=$(rpc plain); rc=$?
eq "review-panel compare: equal scorer and participation compares" "$rc" "0"
has "review-panel compare: names the baseline" "$out" "baseline b1"
out=$(rpc rescored); rc=$?
eq "revision_not_prev_run: a rescore of the baseline is not the candidate; its other scorer leaves no baseline" "$rc" "3"
has "revision_not_prev_run: the compare names the missing comparable baseline" "$out" "same known scorer"
has "revision_not_prev_run: the compare says the rescore was set aside as a revision" "$out" "superseded"
out=$(rpc rescored-same); rc=$?
eq "revision_not_prev_run: a rescore appended last is not the candidate (the newest execution is)" "$rc" "0"
has "revision_not_prev_run: the candidate is the newer execution" "$out" "candidate c1"
has "revision_not_prev_run: its baseline is the rescored earlier execution" "$out" "baseline b1~s1"
out=$(rpc other-scorer --baseline b1); rc=$?
eq "explicit_baseline_cannot_bypass: another scorer refuses an explicit --baseline" "$rc" "3"
has "explicit_baseline_cannot_bypass: the refusal names the rule" "$out" "does not override"
out=$(rpc no-scorer --baseline b1); rc=$?
eq "explicit_baseline_cannot_bypass: None == None never matches legacy rows" "$rc" "3"
out=$(rpc unequal-part --baseline b1); rc=$?
eq "unequal_participation_no_promotion: unequal participation refuses an explicit --baseline" "$rc" "3"
has "unequal_participation_no_promotion: the refusal says participation" "$out" "participation"
out=$(rpc unequal-part); rc=$?
eq "unequal_participation_no_promotion: no default baseline either" "$rc" "3"
out=$(rpc repeat); rc=$?
eq "review-panel compare: a rescore of the candidate is not a second run, the pair still compares" "$rc" "0"
has "review-panel compare: the candidate stays the original execution's row" "$out" "candidate c1"

CLI="$HERE/../observability/compact-ledgers.mjs"
if command -v node >/dev/null 2>&1 && command -v zstd >/dev/null 2>&1; then
mkdir -p "$TMP/archive-home"
TMP="$(cd "$TMP" && pwd -P)" || exit 1
export HOME="$TMP/archive-home" HIMMEL_TMP_ROOT="$TMP"
AREG="$TMP/archive-registry.json"
jq '{ledgers: [.ledgers[] | select(.id == "eval-runs") | .rotation_active = true | .rotation = "baseline-preserving-zst"]}' "$HERE/../observability/ledgers.json" > "$AREG"
export HIMMEL_LEDGER_REGISTRY="$AREG"
NOW=2026-12-10T00:00:00Z
E="$TMP/archive.jsonl"; ACFG='{"modes":"hybrid","temperature":1.0}'
python3 -I - "$HERE/lib" "$E" "$ACFG" >/dev/null <<'PY' || fail "archive fixture rows not written"
import sys
sys.path.insert(0, sys.argv[1])
import eval_runs

def archive_row(run_id, score, *extra):
    rc = eval_runs.main(["append", "--ledger", sys.argv[2], "--eval", "qmd-quality",
                         "--run-id", run_id, "--source", "s", "--config-json", sys.argv[3],
                         "--metrics-json", '{"hybrid.mrr":%s,"hybrid.median_ms":100}' % score,
                         "--cases-json", '{"q1":{"hybrid.mrr":0.8},"q2":{"hybrid.mrr":0.7}}', *extra])
    if rc:
        raise SystemExit("archive fixture row %s not written" % run_id)

for i in range(1, 15):
    archive_row("r%02d" % i, "0.80")
archive_row("rpartial", "0.10", "--status", "partial")
archive_row("rbase", "0.80", "--meta-json", '{"baseline":true}')
archive_row("r15", "0.80")
archive_row("r16", "0.79")
PY
{ jq -c --slurp 'to_entries[] | .key as $i | .value | .ts = (if $i < 14 then "2025-01-\(10 + $i)T00:00:00Z" elif $i == 14 then "2025-02-01T00:00:00Z" elif $i == 15 then "2025-01-03T00:00:00Z" else "2026-12-0\($i - 15)T00:00:00Z" end)' "$E" > "$E.dated" && mv "$E.dated" "$E"; } || fail "archive fixture rows not dated"
for ev in retrieval-eval answer-ab; do python3 "$LIB" append --ledger "$E" --eval "$ev" --run-id "old-$ev" --source s --config-json "$ACFG" --metrics-json '{"m":1}' --status partial >/dev/null 2>&1 || fail "archive fixture row old-$ev not written"; done
{ jq -c 'if .eval == "retrieval-eval" or .eval == "answer-ab" then .ts = "2025-01-01T00:00:00Z" else . end' "$E" > "$E.dated" && mv "$E.dated" "$E"; } || fail "archive fixture old rows not re-dated"
snap() {
  local out rc
  out="$(python3 "$CMP" qmd-quality --ledger "$E" --thresholds "$TH" "$@" 2>&1)"; rc=$?
  printf '%s\nrc=%s\n' "$out" "$rc"
}
declare_variants() { printf '%s\n' "" "--baseline r01" "--best-of 5" "--include-archives" "--include-archives --best-of 17"; }
cp "$E" "$TMP/archive-before.jsonl"
: > "$TMP/snap-before.txt"
while IFS= read -r v; do
  read -ra arr <<< "$v"; { echo "== $v"; HIMMEL_EVAL_RUNS_LEDGER="$E" snap ${arr[@]+"${arr[@]}"}; } >> "$TMP/snap-before.txt"
done < <(declare_variants)
before_total="$(grep -c . "$E")"
if grep -q "no run\|no baseline\|not found\|^rc=[23]" "$TMP/snap-before.txt"; then fail "archive: the pre-compaction compares found their baselines"; else pass "archive: the pre-compaction compares found their baselines"; fi
out="$(HIMMEL_EVAL_RUNS_LEDGER="$E" node "$CLI" --registry "$AREG" --id eval-runs --apply --now "$NOW" 2>&1)"; rc=$?
eq "archive: eval-runs compaction with a rotating registry succeeds" "$rc" "0"
eq "archive: the hot file holds the 90 day rows, the newest ten ok rows of the group and the explicit baseline (2 + 7 + 1) plus the two never-aged evals" "$(grep -c . "$E")" "12"
eq "archive: the newest ten ok rows per (eval, confighash) stay hot whatever their age" "$(jq -r 'select(.status == "ok") | .run_id' "$E" | wc -l | tr -d ' ')" "10"
eq "archive: an explicit baseline row stays hot" "$(jq -r 'select(.meta.baseline == true) | .run_id' "$E")" "rbase"
eq "archive: an old partial row left the hot file" "$(jq -r 'select(.run_id == "rpartial") | .run_id' "$E" | wc -l | tr -d ' ')" "0"
eq "archive: old retrieval-eval and answer-ab rows stay hot whatever their age and status" "$(jq -r 'select(.eval == "retrieval-eval" or .eval == "answer-ab") | .run_id' "$E" | sort | tr "\n" " ")" "old-answer-ab old-retrieval-eval "
eq "archive: the logical stream still holds every row" "$(HIMMEL_EVAL_RUNS_LEDGER="$E" node "$CLI" --registry "$AREG" --id eval-runs --read | wc -l | tr -d ' ')" "$before_total"
eq "archive: the logical stream is byte-identical to the pre-compaction ledger, so a 1.0 config float keeps its confighash" \
  "$(HIMMEL_EVAL_RUNS_LEDGER="$E" node "$CLI" --registry "$AREG" --id eval-runs --read | cksum)" "$(cksum < "$TMP/archive-before.jsonl")"
has "archive: the fixture rows carry the 1.0 float" "$(head -n 1 "$TMP/archive-before.jsonl")" '"temperature":1.0'
: > "$TMP/snap-after.txt"
while IFS= read -r v; do
  read -ra arr <<< "$v"; { echo "== $v"; HIMMEL_EVAL_RUNS_LEDGER="$E" snap ${arr[@]+"${arr[@]}"}; } >> "$TMP/snap-after.txt"
done < <(declare_variants)
eq "archive: eval-compare (default, --baseline, --best-of, --include-archives, paired cases) prints the same output and exit codes after compaction" \
  "$(cksum < "$TMP/snap-after.txt")" "$(cksum < "$TMP/snap-before.txt")"
out="$(python3 "$CMP" qmd-quality --ledger "$E" --thresholds "$TH" --baseline r01 --no-include-archives 2>&1)"; rc=$?
eq "archive: --no-include-archives cannot find an archived baseline (exit 3)" "$rc" "3"
has "archive: that refusal names the missing baseline" "$out" "r01"
out="$(HIMMEL_EVAL_RUNS_LEDGER="$E" python3 "$LIB" append --eval qmd-quality --source s --config-json "$ACFG" --metrics-json '{"hybrid.mrr":0.8}' 2>&1)"; rc=$?
eq "archive: an append to a compacted ledger goes to the hot file" "$rc/$(grep -c . "$E")" "0/13"
eq "archive: the logical stream gains that row once" "$(HIMMEL_EVAL_RUNS_LEDGER="$E" node "$CLI" --registry "$AREG" --id eval-runs --read | wc -l | tr -d ' ')" "$((before_total + 1))"

if command -v flock >/dev/null 2>&1; then
  hot_ck="$(cksum < "$E")"
  flock -x "$E.collect.lock" sleep 4 &
  sleep 0.5
  HIMMEL_EVAL_RUNS_LEDGER="$E" node "$CLI" --registry "$AREG" --id eval-runs --apply --now "$NOW" >/dev/null 2>"$TMP/busy.err"; rc=$?
  if [ "$rc" -ne 0 ] && [ "$(cksum < "$E")" = "$hot_ck" ]; then pass "archive: a compaction against a held collect lock refuses with the rows untouched"; else fail "archive: compaction under a held lock rc=$rc"; fi
  t0=$(date +%s)
  python3 "$LIB" append --ledger "$E" --eval qmd-quality --source s --config-json "$ACFG" --metrics-json '{"hybrid.mrr":0.8}' >/dev/null 2>&1; rc=$?
  eq "archive: an append waits for the held collect lock and then lands" "$rc/$(grep -c . "$E")" "0/14"
  if [ "$(( $(date +%s) - t0 ))" -ge 1 ]; then pass "archive: that append blocked until the lock was released"; else fail "archive: the append did not wait for the lock"; fi
  wait
fi

cp "$E" "$TMP/j.hot"
: > "$E.journal.json"
python3 "$LIB" append --ledger "$E" --eval qmd-quality --source s --config-json "$ACFG" --metrics-json '{"hybrid.mrr":0.8}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ "$(grep -c . "$E")" = "$(grep -c . "$TMP/j.hot")" ]; then pass "archive: an append refuses while a compaction journal is pending"; else fail "archive: append past a journal rc=$rc"; fi
rm -f "$E.journal.json"
printf '{"torn' >> "$E"
python3 "$LIB" append --ledger "$E" --eval qmd-quality --source s --config-json "$ACFG" --metrics-json '{"hybrid.mrr":0.8}' >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then pass "archive: an append refuses a torn tail"; else fail "archive: append onto a torn tail"; fi
cp "$TMP/j.hot" "$E"

set -- "$E".g*.jsonl.zst; zc="$1"
printf 'x' >> "$zc"
out="$(python3 "$CMP" qmd-quality --ledger "$E" --thresholds "$TH" 2>&1)"; rc=$?
eq "archive: a corrupt archive generation fails eval-compare closed (exit 2)" "$rc" "2"
has "archive: the failure names the archive problem" "$out" "unreadable"
out="$(python3 "$CMP" qmd-quality --ledger "$E" --thresholds "$TH" --no-include-archives 2>&1)"; rc=$?
eq "archive: --no-include-archives still reads the hot rows past a corrupt archive (exit 0)" "$rc" "0"
eq "archive: that hot-only compare names a candidate run id" "$(printf '%s' "$out" | grep -Ec 'candidate [^ ]+ \(')" "1"
eq "archive: that hot-only compare names a baseline run id" "$(printf '%s' "$out" | grep -Ec 'vs baseline [^ ]+')" "1"
else
  echo "SKIP archive tests: node or zstd not on PATH"
fi

echo "test-eval-runs: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
