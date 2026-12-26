#!/usr/bin/env bash
# evidence: under run-shell-tests.sh the standalone bundle suite passes without one call to the scheduler of the computer, because its stand-ins answer, and a suite at that path that does call the scheduler fails the run.
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::live_hard_standalone=" */scripts/himmelctl/test/test-standalone-bundle.sh"
# not-shown: the other suites of the ticket (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

while read -r v; do unset "$v"; done < <(git rev-parse --local-env-vars)
[ -z "${GIT_DIR+set}${GIT_WORK_TREE+set}${GIT_INDEX_FILE+set}" ] || { echo "EVIDENCE-CLAIM fails: git still points at another checkout"; exit 1; }
. scripts/lib/prim.sh || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
S="scripts/himmelctl/test/test-standalone-bundle.sh"
unset SUITE_LIVE_HARD SUITE_TIER_MODE

mkdir "$T/tree" "$T/runs" || fail "no scratch directory"
export HIMMEL_TMP_ROOT="$T/runs"
tar --exclude=./.git -cf - . | tar -C "$T/tree" -xf - || fail "cannot copy the tree"
cd "$T/tree" || fail "no copy of the tree"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
if ! { git init -q . && git config gc.auto 0 && git config maintenance.auto false && git add -A && git -c commit.gpgsign=false commit -q -m tree; }; then fail "cannot commit the copy"; fi

bad=""

echo "1. the real suite, run by run-shell-tests.sh"
printf '%s\n' "$S" > "$T/one"
bash scripts/ci/run-shell-tests.sh --only-list "$T/one" . > "$T/real" 2>&1
rc=$?
reached="$(grep -c '^\[LIVE-STATE\] ' "$T/real")"
passed="$(grep -cF "[PASS] $S " "$T/real")"
echo "   exit $rc, suite passed: $passed, reports of a real scheduler call: $reached"
if [ "$rc" -ne 0 ] || [ "$passed" -ne 1 ]; then bad="$bad suite-red"; fi
[ "$reached" -eq 0 ] || bad="$bad real-scheduler-reached"

echo "2. a made-up suite at the same path that lists the real cron jobs"
mkdir -p "$T/root/${S%/*}"
printf '#!/usr/bin/env bash\ncrontab -l >/dev/null 2>&1\nexit 0\n' > "$T/root/$S"
chmod +x "$T/root/$S"
bash scripts/ci/run-shell-tests.sh "$T/root" > "$T/made" 2>&1
rc=$?
hard="$(grep '^\[LIVE-STATE\] ' "$T/made" | grep -vc '\] WARN ')"
echo "   exit $rc, reports that fail the run: $hard"
if [ "$rc" -eq 0 ] || [ "$hard" -eq 0 ]; then bad="$bad call-tolerated"; fi

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
