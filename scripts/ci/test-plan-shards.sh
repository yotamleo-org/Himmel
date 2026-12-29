#!/usr/bin/env bash
# selector: tree-scan
# scripts/ci/test-plan-shards.sh — scripts/ci/plan-shards.sh: the
# plan job's list of shell-unit shards that have a suite to run. Each case runs
# a COPY of plan-shards.sh beside a stub shard-has-work.sh that answers per shard
# and a stub run-shell-tests.sh whose --list fails unless a case gives it a list.
#
#   PS1  every shard has work                  -> all n listed, nothing absent
#   PS2  no shard has work (docs-only)         -> shards=[] , every shard absent
#   PS3  some shards empty                     -> only those with work listed
#   PS4  a probe that fails or prints nothing  -> that shard is listed (fail closed)
#   PS5  a probe that prints garbage           -> that shard is listed (fail closed)
#   PS6  usage error (no / non-numeric n)      -> rc 2
#   PS7  the probe gets the shard spec and root it was asked about
#   PS8  ci.yml feeds the shard matrix and the shard total from the plan output
#   PS9  sizing off the real ledger: a few short suites take 1 shard, every
#        ledger suite keeps all n
#   PS11 a --list with nothing selected -> shards=[] , total 1
#   PS12 a --list that fails or lacks its footer -> the probes at n (fail closed)
#   PS13 the --list gets the runner args after -- and the root
#   PS14 ci.yml runs the shards through home-canary.sh; no home-canary matrix
#   PS15 an empty or missing ledger -> the probes at n
#   PS16 a root omitted before -- defaults to .
#   PS20 n above the 64 cap is clamped to 64 with a message naming CI_MAX_SHARDS,
#        at the planner and through ci.yml's own plan step
#   PS22 ci.yml's plan step with an empty CI_MAX_SHARDS plans a full real-ledger sweep at 32
#   PS24 ci.yml's plan step asks its --list with a SUITE_MANIFEST, as the shards do
#   PS21 n of 0 or a negative value is a usage error naming CI_MAX_SHARDS, and
#        ci.yml's plan step then falls back to its empty output (PS28 sizes it)
#
# Platform guard: bash-only; Linux CI is the caller.
#
# Usage: bash scripts/ci/test-plan-shards.sh
# Exit codes: 0 — all cases passed; 1 — at least one failed.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"

SRC_ROOT="$(cd "$RST_FIXTURE_DIR/../.." && pwd)"
PS="$SUITE_LOCK_SANDBOX/ps"
mkdir -p "$PS"
if [ ! -f "$SRC_ROOT/scripts/ci/plan-shards.sh" ]; then
  fail "missing scripts/ci/plan-shards.sh"
  rst_tally
fi
cp "$SRC_ROOT/scripts/ci/plan-shards.sh" "$PS/plan-shards.sh"
cat > "$PS/shard-has-work.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "${1:-}" "${2:-}" >> "${STUB_LOG:-/dev/null}"
printf '%s\n' "$*" >> "${STUB_ARGS_LOG:-/dev/null}"
k="${1%%/*}"
for a in $STUB_ANSWERS; do
  [ "${a%%=*}" = "$k" ] || continue
  case "${a#*=}" in
    true|false) echo "has_work=${a#*=}" ;;
    fail) echo "boom" >&2; exit 3 ;;
    falsefail) echo "has_work=false"; exit 3 ;;
    junk) echo "has_work=maybe" ;;
  esac
  exit 0
done
exit 0
STUB
cat > "$PS/run-shell-tests.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${RST_LOG:-/dev/null}"
printf '%s\n' "${SUITE_TIER_MODE:-}" >> "${RST_TIER_LOG:-/dev/null}"
printf '%s\n' "${SUITE_MANIFEST:+manifest}" >> "${RST_MANIFEST_LOG:-/dev/null}"
printf '%s\n' "${SUITE_LEAVE_OUT_LIST:-none}|${SUITE_CHANGED_SINCE:-none}|${SUITE_IMPACTED_FROM_BASE:-none}" >> "${RST_SWEEP_LOG:-/dev/null}"
[ "${1:-}" = --list ] || exit 1
case "${STUB_LIST_MODE:-fail}" in fail) exit 1 ;; esac
[ -z "${STUB_TIER_PR:-}" ] || printf 'selection: tier pr\n'
[ -n "${STUB_LIST:-}" ] && sed 's/^/[RUN ] /' "$STUB_LIST"
[ "$STUB_LIST_MODE" = nofooter ] || printf '\n== Summary ==\n(--list: nothing executed)\n'
exit 0
STUB

run_ps() { STUB_ANSWERS="$1" STUB_LOG="$PS/log" bash "$PS/plan-shards.sh" "${@:2}" 2>/dev/null; }
check() {
  local out
  out=$(run_ps "$2" "$3" .)
  if [ "$out" = "$(printf 'shards=%s\nabsent_shards=%s\nshard_total=%s' "$4" "$5" "${6:-$3}")" ]; then pass "$1"; else fail "$1: got [$out]"; fi
}

check "PS1 every shard has work" "1=true 2=true 3=true" 3 "[1,2,3]" ""
check "PS2 docs-only: no shard has work" "1=false 2=false 3=false" 3 "[]" "1 2 3"
check "PS3 some shards empty" "1=true 2=false 3=true 4=false" 4 "[1,3]" "2 4"
check "PS4 a failing and a silent probe stay listed" "1=fail 2=false 3=" 3 "[1,3]" "2"
check "PS4 a probe that prints has_work=false then fails stays listed" "1=falsefail 2=false" 2 "[1]" "2"
check "PS5 a garbage probe answer stays listed" "1=junk 2=false" 2 "[1]" "2"

if STUB_ANSWERS="" bash "$PS/plan-shards.sh" >/dev/null 2>&1; then rc=0; else rc=$?; fi
if [ "$rc" -eq 2 ]; then pass "PS6 no shard count is a usage error"; else fail "PS6 no n: rc $rc"; fi
if STUB_ANSWERS="" bash "$PS/plan-shards.sh" x . >/dev/null 2>&1; then rc=0; else rc=$?; fi
if [ "$rc" -eq 2 ]; then pass "PS6 non-numeric n is a usage error"; else fail "PS6 bad n: rc $rc"; fi

: > "$PS/log"
run_ps "1=true 2=true" 2 /some/root >/dev/null
if [ "$(sort "$PS/log")" = "$(printf '1/2|/some/root\n2/2|/some/root')" ]; then pass "PS7 each probe gets <k>/<n> and the root"; else fail "PS7: $(cat "$PS/log")"; fi

CI="$SRC_ROOT/.github/workflows/ci.yml"
if grep -q 'plan-shards.sh' "$CI" \
   && grep -q "shard: \${{ fromJSON(" "$CI" \
   && grep -q "shards != '\[\]'" "$CI"; then
  pass "PS8 ci.yml builds the shard matrix from the plan and skips an empty list"
else
  fail "PS8 ci.yml does not wire plan-shards.sh into the shard matrix"
fi
total_expr="\${{ needs.plan.outputs.shard_total || (github.event_name == 'pull_request' && 32 || 8) }}"
if grep -qF "home-canary.sh --shard \${{ matrix.shard }}/$total_expr ." "$CI" \
   && grep -qF "SHARD_TOTAL: $total_expr" "$CI" \
   && grep -qF -- "--shards \"\$SHARD_TOTAL\"" "$CI" \
   && grep -qF "shard_total: \${{ steps.shards.outputs.shard_total }}" "$CI"; then
  pass "PS8 the shards and the aggregator take N from the plan, one shared fallback without one"
else
  fail "PS8 ci.yml does not feed shard_total to the shard run and the aggregator verify"
fi

if grep -qF -- "run: bash scripts/ci/home-canary.sh --shard \${{ matrix.shard }}/$total_expr ." "$CI" \
   && ! grep -qE '^  (fail-fast-)?home-canary:' "$CI" \
   && ! grep -qF "canary_shards" "$CI" \
   && ! grep -qF "canary_total" "$CI" \
   && ! grep -qF "HOME_CANARY_RUNNER_FAIL_OK" "$CI"; then
  pass "PS14 the shell-unit shards run through home-canary.sh on the plan's shard total, no second matrix"
else
  fail "PS14 ci.yml does not run the shards through home-canary.sh (or still has the home-canary matrix)"
fi

quick_block="$(awk '/^  ci-quick:/ { j = 1; next } j && /^  [A-Za-z0-9_-]+:[ ]*(#.*)?$/ { exit } j { print }' "$CI")"
sink_step="$(printf '%s\n' "$quick_block" | awk '/^      - id: unchecked-mktemp-range__read-sinks[ ]*$/ { s = 1; print; next } s && /^      - / { exit } s { print }')"
group_out="$(printf '%s\n' "$quick_block" | grep -F "steps.unchecked-mktemp-range__read-sinks.outcome")"
ps14b_ok=0
case "$sink_step" in
  *"continue-on-error"*) ;;
  *"if: \${{ !cancelled() && github.event_name == 'pull_request' }}"*"check-host-file-read-sinks.sh --range --merge-ref"*)
    [ -n "$group_out" ] && ps14b_ok=1 ;;
esac
if [ "$ps14b_ok" = 1 ]; then
  pass "PS14b check-host-file-read-sinks.sh gates through the unchecked-mktemp-range group in ci-quick"
else
  fail "PS14b check-host-file-read-sinks.sh is not a gating ci-quick step of the unchecked-mktemp-range group"
fi

cp "$SRC_ROOT/scripts/ci/suite-durations.tsv" "$PS/real-ledger.tsv"
size() {
  STUB_LIST="$1" STUB_LIST_MODE="${4:-ok}" SUITE_DURATIONS="$2" STUB_ANSWERS="${STUB_ANSWERS:-}" \
    bash "$PS/plan-shards.sh" "$3" . 2>/dev/null
}
grep -v '^#' "$PS/real-ledger.tsv" | awk -F'\t' '$2 ~ /^[0-9]+$/ && $2 <= 20 { print $1 }' | head -5 > "$PS/small.list"
grep -v '^#' "$PS/real-ledger.tsv" | awk -F'\t' '$2 ~ /^[0-9]+$/ { print $1 }' > "$PS/all.list"
want=$(printf 'shards=[1]\nabsent_shards=\nshard_total=1')
out=$(size "$PS/small.list" "$PS/real-ledger.tsv" 8)
if [ "$(wc -l < "$PS/small.list")" -eq 5 ] && [ "$out" = "$want" ]; then pass "PS9 five short real suites take one shard"; else fail "PS9 small: got [$out]"; fi
out=$(size "$PS/all.list" "$PS/real-ledger.tsv" 8)
t=$(printf '%s\n' "$out" | sed -n 's/^shard_total=//p')
case "$t" in 6|7|8) want=$(printf 'shards=[%s]\nabsent_shards=\nshard_total=%s' "$(seq 1 "$t" | paste -sd, -)" "$t") ;; *) want=x ;; esac
if [ "$out" = "$want" ]; then pass "PS9 every real ledger suite keeps 6-8 of 8 shards"; else fail "PS9 all: got [$out]"; fi

printf 'a\t500\nb\t400\nc\t300\nd\t200\ne\t100\n' > "$PS/hand.tsv"
printf 'a\nb\nc\nd\ne\n' > "$PS/hand.list"
want=$(printf 'shards=[1,2,3]\nabsent_shards=\nshard_total=3')
out=$(size "$PS/hand.list" "$PS/hand.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS10 the smallest N at the longest-shard floor wins"; else fail "PS10 floor: got [$out]"; fi
want=$(printf 'shards=[1,2]\nabsent_shards=\nshard_total=2')
out=$(size "$PS/hand.list" "$PS/hand.tsv" 2)
if [ "$out" = "$want" ]; then pass "PS10 a span over target at n keeps n"; else fail "PS10 n=2: got [$out]"; fi
printf 'a\t80\nb\t70\nc\t60\nd\t50\ne\t40\n' > "$PS/ninety.tsv"
want=$(printf 'shards=[1,2,3,4]\nabsent_shards=\nshard_total=4')
out=$(size "$PS/hand.list" "$PS/ninety.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS10 the smallest N within 90 s wins (N=4 at 90s)"; else fail "PS10 90 s: got [$out]"; fi
printf 'a\t500\nb\t300\nc\t100\n' > "$PS/med.tsv"
printf 'x\ny\nc\n' > "$PS/med.list"
want=$(printf 'shards=[1,2,3]\nabsent_shards=\nshard_total=3')
out=$(size "$PS/med.list" "$PS/med.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS10 a suite absent from the ledger costs the median"; else fail "PS10 median: got [$out]"; fi

: > "$PS/empty.list"
want=$(printf 'shards=[]\nabsent_shards=1\nshard_total=1')
out=$(size "$PS/empty.list" "$PS/hand.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS11 nothing selected starts no shard"; else fail "PS11: got [$out]"; fi

want=$(printf 'shards=[1,2]\nabsent_shards=\nshard_total=2')
out=$(STUB_ANSWERS="1=true 2=true" size "$PS/hand.list" "$PS/hand.tsv" 2 fail)
if [ "$out" = "$want" ]; then pass "PS12 a failed --list falls back to the probes at n"; else fail "PS12 fail: got [$out]"; fi
want=$(printf 'shards=[1,2,3]\nabsent_shards=\nshard_total=3')
out=$(size "$PS/small.list" "$PS/real-ledger.tsv" 3 nofooter)
if [ "$out" = "$want" ]; then pass "PS12 a --list without its footer falls back to the probes at n"; else fail "PS12 nofooter: got [$out]"; fi

: > "$PS/rst.log"
STUB_LIST="$PS/hand.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/hand.tsv" RST_LOG="$PS/rst.log" \
  bash "$PS/plan-shards.sh" 8 /some/root -- --impacted a..b >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$PS/rst.log")" = "--list --impacted a..b /some/root" ]; then pass "PS13 the --list gets the runner args and the root"; else fail "PS13: rc=$rc $(cat "$PS/rst.log")"; fi

want=$(printf 'shards=[1,2,3]\nabsent_shards=\nshard_total=3\ntier_mode=pr')
out=$(STUB_TIER_PR=1 size "$PS/hand.list" "$PS/hand.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS26 a non-selector trust-path selection (tier pr) is passed on as tier_mode=pr"; else fail "PS26 tier pr: got [$out]"; fi
want=$(printf 'shards=[]\nabsent_shards=1\nshard_total=1\ntier_mode=pr')
out=$(STUB_TIER_PR=1 size "$PS/empty.list" "$PS/hand.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS26 tier_mode=pr also rides an empty selection"; else fail "PS26 empty: got [$out]"; fi
out=$(size "$PS/hand.list" "$PS/hand.tsv" 8)
case "$out" in *tier_mode*) fail "PS26 no tier line expected without tier pr: [$out]" ;; *) pass "PS26 no tier_mode line without tier pr" ;; esac

: > "$PS/empty.tsv"
want=$(printf 'shards=[1,2,3,4,5,6,7,8]\nabsent_shards=\nshard_total=8')
out=$(size "$PS/hand.list" "$PS/empty.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS15 an empty ledger still runs the selection"; else fail "PS15 empty: got [$out]"; fi
out=$(size "$PS/hand.list" "$PS/no-such-ledger.tsv" 8)
if [ "$out" = "$want" ]; then pass "PS15 a missing ledger still runs the selection"; else fail "PS15 missing: got [$out]"; fi

: > "$PS/rst.log"
STUB_LIST="$PS/hand.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/hand.tsv" RST_LOG="$PS/rst.log" \
  bash "$PS/plan-shards.sh" 8 -- --impacted a..b >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$PS/rst.log")" = "--list --impacted a..b ." ]; then pass "PS16 an omitted root defaults to ."; else fail "PS16: rc=$rc $(cat "$PS/rst.log")"; fi

: > "$PS/args.log"
STUB_ARGS_LOG="$PS/args.log" STUB_ANSWERS="1=true 2=true" \
  bash "$PS/plan-shards.sh" 2 /some/root -- --impacted a..b >/dev/null 2>&1
if [ "$(sort "$PS/args.log")" = "$(printf '1/2 /some/root -- --impacted a..b\n2/2 /some/root -- --impacted a..b')" ]; then pass "PS17 each probe gets the runner args"; else fail "PS17: $(cat "$PS/args.log")"; fi
: > "$PS/args.log"
STUB_ARGS_LOG="$PS/args.log" STUB_ANSWERS="1=true 2=true" \
  bash "$PS/plan-shards.sh" 2 /some/root >/dev/null 2>&1
if [ "$(sort "$PS/args.log")" = "$(printf '1/2 /some/root\n2/2 /some/root')" ]; then pass "PS17 no runner args, none passed to the probes"; else fail "PS17 none: $(cat "$PS/args.log")"; fi

step_dir="$PS/step"
mkdir -p "$step_dir/scripts/ci"
cat > "$step_dir/scripts/ci/plan-shards.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STEP_ARGS_LOG"
printf 'shards=[1]\nabsent_shards=\nshard_total=1\n'
STUB
CI_JSON="$PS/ci.json"
bash "$SRC_ROOT/scripts/lib/testlib-yaml-to-json.sh" "$CI" > "$CI_JSON"
run_plan_step() {
  python3 -I - "$CI_JSON" "$1" "$step_dir/$1.run" <<'PY' || return 1
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
step = next(s for s in doc["jobs"]["plan"]["steps"] if s.get("id") == sys.argv[2])
if step["env"].get("CI_MAX_SHARDS") != "${{ vars.CI_MAX_SHARDS }}":
    sys.exit(1)
open(sys.argv[3], "w").write(step["run"])
PY
  : > "$step_dir/args.log"
  step_rc=0
  (cd "$step_dir" && RUNNER_TEMP="$step_dir" GITHUB_OUTPUT="$step_dir/gho" STEP_ARGS_LOG="$step_dir/args.log" \
     PR_BASE_SHA=abc PR_BASE_REF=main DEFAULT_BRANCH=main CI_MAX_SHARDS="$2" bash "$step_dir/$1.run" >/dev/null 2>&1) || step_rc=$?
  cat "$step_dir/args.log"
  return "$step_rc"
}
if got=$(run_plan_step shards "") && [ "$got" = "32 ." ]; then pass "PS18 shards: variable empty plans at 32"; else fail "PS18 shards empty: got [$got]"; fi
if got=$(run_plan_step shards 8) && [ "$got" = "8 ." ]; then pass "PS18 shards: variable 8 plans at 8"; else fail "PS18 shards 8: got [$got]"; fi

check "PS19 a 16-shard plan lists all 16" "1=true 2=true 3=true 4=true 5=true 6=true 7=true 8=true 9=true 10=true 11=true 12=true 13=true 14=true 15=true 16=true" 16 "[1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16]" ""

shard_total_of() { printf '%s\n' "$1" | sed -n 's/^shard_total=//p'; }
out=$(STUB_ANSWERS="" bash "$PS/plan-shards.sh" 500 . 2>"$PS/clamp.err")
if [ "$(shard_total_of "$out")" = 64 ]; then pass "PS20 n=500 plans 64 shards"; else fail "PS20 n=500: got [$(shard_total_of "$out")]"; fi
if grep -q 'CI_MAX_SHARDS' "$PS/clamp.err"; then pass "PS20 the clamp message names CI_MAX_SHARDS"; else fail "PS20 clamp message: [$(cat "$PS/clamp.err")]"; fi
out=$(STUB_ANSWERS="" bash "$PS/plan-shards.sh" 64 . 2>"$PS/clamp.err")
if [ "$(shard_total_of "$out")" = 64 ] && [ ! -s "$PS/clamp.err" ]; then pass "PS20 n=64 is the cap itself, not clamped"; else fail "PS20 n=64: [$(shard_total_of "$out")] [$(cat "$PS/clamp.err")]"; fi

real_dir="$PS/real"
mkdir -p "$real_dir/scripts/ci"
cp "$PS/plan-shards.sh" "$PS/shard-has-work.sh" "$PS/run-shell-tests.sh" "$real_dir/scripts/ci/"
run_real_step() {
  python3 -I - "$CI_JSON" "$real_dir/shards.run" <<'PY' || return 1
import json, sys
doc = json.load(open(sys.argv[1], encoding="utf-8"))
step = next(s for s in doc["jobs"]["plan"]["steps"] if s.get("id") == "shards")
if step["env"].get("EVENT_NAME") != "${{ github.event_name }}":
    sys.exit(1)
open(sys.argv[2], "w").write(step["run"])
PY
  : > "$real_dir/gho"
  step_rc=0
  (cd "$real_dir" && RUNNER_TEMP="$real_dir" GITHUB_OUTPUT="$real_dir/gho" STUB_ANSWERS="" \
     PR_BASE_SHA=abc PR_BASE_REF=main DEFAULT_BRANCH=main CI_MAX_SHARDS="$1" bash "$real_dir/shards.run" >/dev/null 2>&1) || step_rc=$?
  echo "$step_rc" > "$real_dir/step.rc"
  sed -n 's/^shard_total=//p' "$real_dir/gho"
  return "$step_rc"
}
if got=$(run_real_step 500) && [ "$got" = 64 ]; then pass "PS20 ci.yml's plan step with CI_MAX_SHARDS=500 plans 64"; else fail "PS20 plan step 500: got [$got]"; fi

if got=$(STUB_LIST="$PS/all.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/real-ledger.tsv" run_real_step "") && [ "$got" = 32 ]; then pass "PS22 an empty CI_MAX_SHARDS plans a full real-ledger sweep at 32"; else fail "PS22 empty full sweep: got [$got]"; fi

: > "$PS/tier.log"
if STUB_LIST="$PS/small.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/real-ledger.tsv" RST_TIER_LOG="$PS/tier.log" run_real_step "" >/dev/null \
   && [ "$(sort -u "$PS/tier.log")" = impacted ]; then pass "PS23 the plan step lists under SUITE_TIER_MODE=impacted"; else fail "PS23 plan step failed or tier: got [$(cat "$PS/tier.log")] rc $(cat "$real_dir/step.rc")"; fi

: > "$PS/manifest.log"
if STUB_LIST="$PS/small.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/real-ledger.tsv" RST_MANIFEST_LOG="$PS/manifest.log" run_real_step "" >/dev/null \
   && [ "$(sort -u "$PS/manifest.log")" = manifest ]; then pass "PS24 the plan step lists with a SUITE_MANIFEST, like the shards"; else fail "PS24 plan step failed or no SUITE_MANIFEST: got [$(cat "$PS/manifest.log")] rc $(cat "$real_dir/step.rc")"; fi

for ev in schedule workflow_dispatch; do
  : > "$PS/tier.log"; : > "$PS/sweep.log"
  if got=$(EVENT_NAME=$ev STUB_LIST="$PS/all.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/real-ledger.tsv" RST_TIER_LOG="$PS/tier.log" RST_SWEEP_LOG="$PS/sweep.log" run_real_step "") \
     && [ "$got" = 32 ] && [ "$(sort -u "$PS/tier.log")" = all ] \
     && [ "$(sort -u "$PS/sweep.log")" = 'scripts/ci/full-run-leaves-out.txt|none|none' ]; then
    pass "PS29 $ev takes a shard plan over the full sweep"
  else
    fail "PS29 $ev: shards [$got] tier [$(cat "$PS/tier.log")] env [$(cat "$PS/sweep.log")]"
  fi
done

for bad in 0 -3; do
  if STUB_ANSWERS="" bash "$PS/plan-shards.sh" "$bad" . >"$PS/bad.out" 2>"$PS/bad.err"; then rc=0; else rc=$?; fi
  if [ "$rc" -eq 2 ] && [ ! -s "$PS/bad.out" ]; then pass "PS21 n=$bad is a usage error with no plan"; else fail "PS21 n=$bad: rc $rc [$(cat "$PS/bad.out")]"; fi
  if grep -q 'CI_MAX_SHARDS' "$PS/bad.err"; then pass "PS21 n=$bad message names CI_MAX_SHARDS"; else fail "PS21 n=$bad message: [$(cat "$PS/bad.err")]"; fi
  got=$(run_real_step "$bad")
  if [ -z "$got" ] && [ "$(cat "$real_dir/step.rc")" = 0 ]; then pass "PS21 plan step with CI_MAX_SHARDS=$bad succeeds and leaves no shard_total"; else fail "PS21 plan step $bad: got [$got] rc $(cat "$real_dir/step.rc")"; fi
done

shard_sites() {
  python3 -I - "$@" <<'PY'
import json, re, sys
path, event, shards, total = sys.argv[1:5]
text = open(path, encoding="utf-8").read()
sites = (r"^        shard: \$\{\{ (.+) \}\}$",
         r"home-canary\.sh --shard \$\{\{ matrix\.shard \}\}/\$\{\{ (.+) \}\} \.$",
         # the aggregator's, not the nightly-only catch step's
         r"^          SHARD_TOTAL: \$\{\{ (.+) \}\}(?=\n        run: \|\n          bash scripts/ci/impacted-selection\.sh)")
context = {"github.event_name": event, "needs.plan.outputs.shards": shards, "needs.plan.outputs.shard_total": total}
got = []
for site in sites:
    found = re.findall(site, text, re.M)
    if len(found) != 1:
        sys.exit("%d matches for %s" % (len(found), site))
    expr = found[0].replace("||", " or ").replace("&&", " and ")
    for name in sorted(context, key=len, reverse=True):
        expr = expr.replace(name, repr(context[name]))
    got.append(eval(expr, {"__builtins__": {}, "fromJSON": json.loads}))
print(",".join(map(str, got[0])), got[1], got[2])
PY
}
no_plan_want() {
  case "$1" in
    pull_request) echo "$(seq 1 32 | paste -sd, -) 32 32" ;;
    *) echo "$(seq 1 8 | paste -sd, -) 8 8" ;;
  esac
}
for ev in pull_request schedule workflow_dispatch; do
  got=$(shard_sites "$CI" "$ev" "" "" 2>&1)
  if [ "$got" = "$(no_plan_want "$ev")" ]; then pass "PS28 $ev without a plan: shards and totals [$got]"; else fail "PS28 $ev without a plan: got [$got] want [$(no_plan_want "$ev")]"; fi
done
got=$(shard_sites "$CI" pull_request "[1,3]" 4 2>&1)
if [ "$got" = "1,3 4 4" ]; then pass "PS28 a plan's own shards and total win over the fallback"; else fail "PS28 planned: got [$got]"; fi
for site in '^        shard: ' 'home-canary.sh --shard ' '^          SHARD_TOTAL: '; do
  sed "/$site/s/github.event_name == 'pull_request' && [^|]* || //" "$CI" > "$PS/ci-mutant.yml"
  if got=$(shard_sites "$PS/ci-mutant.yml" pull_request "" "" 2>&1) && ! cmp -s "$CI" "$PS/ci-mutant.yml" && [ "$got" != "$(no_plan_want pull_request)" ]; then pass "PS28 control: the 8 fallback left at [$site] is caught"; else fail "PS28 control [$site]: got [$got]"; fi
done

size_err() {
  { STUB_LIST="$1" STUB_LIST_MODE=ok SUITE_DURATIONS="$2" bash "$PS/plan-shards.sh" "$3" . >/dev/null; } 2>&1
}
err=$(size_err "$PS/hand.list" "$PS/hand.tsv" 8); rc=$?
if [ "$rc" -eq 0 ] && [ "$err" = "plan-shards.sh: predicted longest shard 500s at N=3 of 8" ]; then pass "PS25 the plan reports its predicted longest shard"; else fail "PS25 predicted: rc=$rc got [$err]"; fi
printf 'a\t500\nb\t800\nc\t300\nd\t200\ne\t100\n' > "$PS/grown.tsv"
err=$(size_err "$PS/hand.list" "$PS/grown.tsv" 8); rc=$?
if [ "$rc" -eq 0 ] && [ "$err" = "plan-shards.sh: predicted longest shard 800s at N=3 of 8" ]; then pass "PS25 a suite grown 2x is the longest shard alone, the rest moved off it"; else fail "PS25 grown: rc=$rc got [$err]"; fi

printf '*/a  fixed port\n' > "$PS/deny.txt"
err=$({ SUITE_PARALLEL_DENY="$PS/deny.txt" STUB_LIST="$PS/hand.list" STUB_LIST_MODE=ok SUITE_DURATIONS="$PS/hand.tsv" bash "$PS/plan-shards.sh" 8 . >/dev/null; } 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$err" = "plan-shards.sh: predicted longest shard 2000s at N=2 of 8" ]; then pass "PS27 a run-alone suite is charged 4x in the plan"; else fail "PS27 weighted: rc=$rc got [$err]"; fi

T=$(printf '\t')
job="shell-unit-shard (ubuntu-latest, 12)${T}Run bash scripts/ci/home-canary.sh --shard 12/20 ."
{
  printf '%s%s2026-10-31T05:07:48.7255663Z [PASS] scripts/guardrails/test-lesson-write-fence.sh (84s)\n' "$job" "$T"
  printf '%s%s2026-10-31T05:07:48.7255992Z [PASS] scripts/handover/chief-kit/test-chief-wait-pool.sh (125s)\n' "$job" "$T"
  printf '%s%s2026-10-31T05:07:48.7256553Z [RETRY] scripts/handover/chief-kit/test-chief-wait-b.sh failed (rc=1); re-running it once\n' "$job" "$T"
  printf '%s%s2026-10-31T05:07:48.7271309Z [QUARANTINE] scripts/handover/chief-kit/test-chief-wait-b.sh (rc=1, 499s) — tier quarantine, not failing the run\n' "$job" "$T"
  printf '%s%s2026-10-31T05:07:48.7271999Z [FLAKE] scripts/flaky-fixture/test-retry.sh (first run rc=1, passed on retry, 90s)\n' "$job" "$T"
} > "$PS/shard12.log"
recipe=$(grep -m1 "^#     | sed -nE '" "$SRC_ROOT/scripts/ci/suite-durations.tsv")
recipe=${recipe#"#     | sed -nE '"}
recipe=${recipe%"' \\"}
got=$(sed -nE "$recipe" "$PS/shard12.log" | sort -u)
want=$(printf 'scripts/flaky-fixture/test-retry.sh\t90\nscripts/guardrails/test-lesson-write-fence.sh\t84\nscripts/handover/chief-kit/test-chief-wait-b.sh\t499\nscripts/handover/chief-kit/test-chief-wait-pool.sh\t125')
if [ -n "$recipe" ] && [ "$got" = "$want" ]; then pass "PS26 the REFRESH recipe harvests a quarantined suite's and a retried suite's seconds"; else fail "PS26 recipe [$recipe]: got [$got]"; fi

rst_tally
