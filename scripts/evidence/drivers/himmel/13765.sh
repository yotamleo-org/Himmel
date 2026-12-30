#!/usr/bin/env bash
# verify: feature
# mutate: scripts/ci/no-result-rerun.sh::exec bash "$HERE/rerun-head.sh" --exact-run "$run"
# tools: bun
# evidence: a red pull request run in which no job reached a result gets one rerun and none beside a real failure; a bun run that only ran out of time records it (https://docs.github.com/actions)
# not-shown: the workflow on GitHub with its token and rights, the artifact uploads and the 25 minute job clock (https://docs.github.com/actions/reference/limits)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset BUN_TEST_LIMIT_S BUN_TEST_TOTAL_S BUN_TEST_JOBS BUN_JOB_STARTED NO_RESULT_DIR GITHUB_ACTIONS GITHUB_STEP_SUMMARY
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13765.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/slow" "$w/broken" || fail "fixture folders"
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
run="{\"databaseId\":100,\"status\":\"completed\",\"conclusion\":\"failure\",\"event\":\"pull_request\",\"headBranch\":\"feat/x\",\"headSha\":\"$sha\",\"workflowName\":\"CI\",\"attempt\":1}"
case "$1 $2" in
  "api --paginate")
    case "$3" in
      */jobs\?*) cat "$EV/jobs.json" ;;
      */artifacts\?*) echo '{"artifacts":[{"name":"no-result-shard1-attempt1"}]}' ;;
    esac ;;
  "run view") echo "$run" ;;
  "pr list") echo "[{\"number\":7,\"headRefName\":\"feat/x\",\"headRefOid\":\"$sha\",\"isCrossRepository\":false}]" ;;
  "run list") echo "[$run]" ;;
  "run rerun") echo "gh $*" >> "$EV/reruns" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$w/bin/gh" || fail "fixture stub"

job() { printf '{"name":"shell-unit-shard (ubuntu-latest, %s)","conclusion":"failure"}' "$1"; }
ask() {
  rm -f "$w/reruns"
  rc=0
  PATH="$w/bin:$PATH" GH_REPO=o/r EV="$w" bash "$src/scripts/ci/no-result-rerun.sh" 100 > "$w/out" 2>&1 || rc=$?
  cat "$w/out"
  echo "exit $rc, rerun asked: $(cat "$w/reruns" 2>/dev/null || echo none)"
}

echo "one failed job, and it left a no-result record"
printf '{"jobs":[%s]}' "$(job 1)" > "$w/jobs.json"
ask
{ [ "$rc" -eq 0 ] && [ "$(cat "$w/reruns" 2>/dev/null)" = "gh run rerun -R o/r 100 --failed" ]; } || fail "no single rerun (exit $rc)"

echo "a second failed job with no record beside it: a real failure"
printf '{"jobs":[%s,%s]}' "$(job 1)" "$(job 2)" > "$w/jobs.json"
ask
{ [ "$rc" -eq 0 ] && [ ! -e "$w/reruns" ] && grep -q 'left no no-result record' "$w/out"; } || fail "a run with a real failure was not refused (exit $rc)"

printf 'import { test } from "bun:test";\ntest("never ends", () => { Bun.sleepSync(600000); });\n' > "$w/slow/a.test.ts"
printf 'import { test, expect } from "bun:test";\ntest("is wrong", () => expect(1).toBe(2));\ntest("never ends", () => { Bun.sleepSync(600000); });\n' > "$w/broken/b.test.ts"
bun_run() {
  rm -rf "$w/nr"
  rc=0
  (cd "$w" && NO_RESULT_DIR="$w/nr" BUN_TEST_JOBS=1 BUN_TEST_LIMIT_S=3 BUN_TEST_TOTAL_S=8 bash "$src/scripts/ci/run-bun-tests.sh" "$1" "$1" > "$w/out" 2>&1) || rc=$?
  grep -E '^\[(PASS|FAIL|TIMEOUT)\]|\(fail\)' "$w/out" | sed -E 's/ \[[0-9.]+m?s\]$//'
  echo "exit $rc, no-result.txt: $(cat "$w/nr/no-result.txt" 2>/dev/null || echo none)"
}

echo "a bun suite that only runs out of time, limit 3 s"
bun_run slow
{ [ "$rc" -ne 0 ] && [ "$(cat "$w/nr/no-result.txt" 2>/dev/null)" = slow ]; } || fail "no no-result.txt for a suite that only ran out of time (exit $rc)"

echo "the same with one failing test before the hang"
bun_run broken
{ [ "$rc" -ne 0 ] && grep -q '(fail)' "$w/out" && [ ! -e "$w/nr/no-result.txt" ]; } || fail "a suite with a failing test left no-result.txt, or did not fail (exit $rc)"
echo "EVIDENCE-CLAIM holds"
exit 0
