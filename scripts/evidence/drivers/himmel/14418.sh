#!/usr/bin/env bash
# evidence: ci.yml's own shard step, run as a scheduled run would run it, plans the full sweep on more than 8 shards with a shorter predicted longest shard than 8 give, and a runner whose run budget is spent with no failed suite says it ran out of time and names the suite it did not run.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::printf '%s\n' "$ran_out" >&2
# not-shown: the real time of a scheduled run on GitHub, which only the runs after the merge show (https://docs.github.com/actions)
set -u
unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_IMPACTED_FROM_BASE SUITE_MANIFEST SUITE_DURATIONS SUITE_PARALLEL_DENY SUITE_LEAVE_OUT_LIST GITHUB_ACTIONS

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
out="$(tmpdir)" || fail "no temp dir"
disk="$repo/proof-tmp.$$"
trap 'rm -rf "$out" "$disk"' EXIT

echo "1. the plan job runs on a scheduled run"
python3 -I - "$out/step" <<'PY' || fail "the plan job or its shard step is for pull requests only"
import sys, yaml
job = yaml.safe_load(open(".github/workflows/ci.yml", encoding="utf-8"))["jobs"]["plan"]
step = next(s for s in job["steps"] if s.get("id") == "shards")
if "if" in job or "if" in step:
    sys.exit(1)
open(sys.argv[1], "w").write(step["run"])
PY

echo "2. its shard step, as a scheduled run"
: > "$out/gho"
EVENT_NAME=schedule PR_BASE_SHA='' PR_BASE_REF='' DEFAULT_BRANCH=main CI_MAX_SHARDS='' RUNNER_TEMP="$out" GITHUB_OUTPUT="$out/gho" \
    bash "$out/step" > "$out/plan.log" 2>&1 || fail "the shard step failed"
n="$(sed -n 's/^shard_total=//p' "$out/gho")"
planned="$(sed -n 's/.*predicted longest shard \([0-9]*\)s.*/\1/p' "$out/plan.log")"
echo "   ${n:-no} shards, longest predicted ${planned:-nothing} s"
[ "${n:-0}" -gt 8 ] || fail "the sweep is planned on ${n:-no} shards"

echo "3. the same sweep on 8 shards"
export SUITE_TIER_MODE="all"
export SUITE_LEAVE_OUT_LIST="scripts/ci/full-run-leaves-out.txt"
said8="$(bash scripts/ci/plan-shards.sh 8 . 2>&1 >/dev/null)" || fail "the 8-shard plan failed"
eight="$(sed -n 's/.*predicted longest shard \([0-9]*\)s.*/\1/p' <<< "$said8")"
unset SUITE_TIER_MODE SUITE_LEAVE_OUT_LIST
echo "   longest predicted ${eight:-nothing} s"
[ -n "$planned" ] && [ -n "$eight" ] && [ "$eight" -gt "$planned" ] || fail "8 shards are not slower"

echo "4. a spent run budget with no failed suite"
mkdir -p "$out/box/scripts" || fail "no sandbox"
printf '#!/usr/bin/env bash\nsleep 3\n' > "$out/box/scripts/test-a.sh"
printf '#!/usr/bin/env bash\ntrue\n' > "$out/box/scripts/test-b.sh"
said="$(cd "$out/box" && HIMMEL_TMP_ROOT="$disk" SUITE_RUN_BUDGET=1 SUITE_TIMEOUT=60 SUITE_JOBS=1 SUITE_ROTATE=0 SUITE_LOCK_DIR="$out/lock" bash "$repo/scripts/ci/run-shell-tests.sh" "$out/box/scripts" 2>&1)"
printf '%s\n' "$said" | grep -E 'run budget of 1s expired|^ran out of time'
grep -q '^ran out of time: no suite failed' <<< "$said" || fail "nothing says it ran out of time"
grep -q '/scripts/test-b\.sh$' <<< "$said" || fail "the unrun suite is not named"

echo "EVIDENCE-CLAIM holds"
