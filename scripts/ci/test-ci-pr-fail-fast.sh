#!/usr/bin/env bash
# Promise: a failed matrix worker leaves every sibling and independent check
# running, while each required aggregator still rejects an incomplete run.
# Usage: bash scripts/ci/test-ci-pr-fail-fast.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

failfast_of() {
  awk -v job="$1" '
    /^  [A-Za-z0-9_-]+:[ ]*(#.*)?$/ { cur = $1; sub(/:$/, "", cur) }
    cur == job && /^      fail-fast:/ { sub(/^      fail-fast:[ ]*/, ""); sub(/[ ]+#.*$/, ""); print; exit }
  ' "$CI_YML"
}

for job in node-suites bun-suites shell-unit-shard; do
  if [ "$(failfast_of "$job")" = false ]; then ok "$job lets every worker finish"
  else bad "$job must set fail-fast: false"; fi
done

for aggregate in shell-unit bun-suites-result; do
body="$(awk '
  $0 == "  " job ":" { j = 1; next }
  j && /^  [A-Za-z0-9_-]+:/ { j = 0 }
  j && /- name: Every .* must have passed/ { s = 1; next }
  s && /^        run: \|/ { r = 1; next }
  s && r && /^          / { sub(/^          /, ""); print; next }
  s && r { exit }
' job="$aggregate" "$CI_YML")"

if [ -z "$body" ]; then
  bad "could not extract the $aggregate rollup step"
else
  for res in failure cancelled skipped; do
    SHARDS_RESULT="$res" bash -c "$body" >/dev/null 2>&1; rc=$?
    if [ "$rc" -eq 1 ]; then ok "$aggregate: rollup '$res' fails the aggregator"
    else bad "$aggregate: rollup '$res' exited $rc (expected 1, never green)"; fi
  done
  SHARDS_RESULT=success bash -c "$body" >/dev/null 2>&1; rc=$?
  if [ "$rc" -eq 0 ]; then ok "$aggregate: rollup 'success' passes the aggregator"
  else bad "$aggregate: rollup 'success' exited $rc (expected 0)"; fi
fi
done

bun_aggregate="$(awk '/^  bun-suites-result:/ { j = 1; next } j && /^  [A-Za-z0-9_-]+:/ { exit } j { print }' "$CI_YML")"
for required in '    name: bun-suites (ubuntu-latest)' '    needs: bun-suites' \
  '    if: always()' "          SHARDS_RESULT: \${{ needs.bun-suites.result }}"; do
  if grep -qxF "$required" <<< "$bun_aggregate"; then ok "bun aggregate: $required"
  else bad "bun aggregate missing $required"; fi
done

no_cancel_jobs() {
  local rc
  grep -Eq '^  fail-fast-|gh run cancel' "$1"
  rc=$?
  case "$rc" in
    0) bad "a job can cancel independent checks on the same head" ;;
    1) ok "no run cancellation jobs" ;;
    *) bad "could not search $1 for cancellation jobs (grep rc=$rc)" ;;
  esac
}
no_cancel_jobs "$CI_YML"
out="$(no_cancel_jobs "$ROOT/scripts" 2>&1)"
if grep -qF 'FAIL - could not search' <<< "$out"; then ok "a grep error is not a clean cancellation check"
else bad "a grep error was reported as: $out"; fi
if python3 -I - "$CI_YML" <<'PYAML'
import sys
try:
    import yaml
except ImportError:
    sys.exit("Install PyYAML for python3 as pinned in .github/ci-image/requirements-ci.txt")

with open(sys.argv[1]) as source:
    workflow = yaml.safe_load(source)
report = workflow["jobs"].pop("main-sweep-report", {})
if report.get("permissions") != {"actions": "write"} or len(report.get("steps", [])) != 1 or not report["steps"][0]["run"].startswith("gh workflow run main-sweep-red.yml "):
    sys.exit("main-sweep-report may only start main-sweep-red.yml")
for name, scope in [("workflow", workflow), *workflow["jobs"].items()]:
    permissions = scope.get("permissions", {})
    if permissions == "write-all" or (isinstance(permissions, dict) and permissions.get("actions") == "write"):
        sys.exit(f"{name} grants Actions write access via {permissions}")
PYAML
then ok "no actions write permission but the one that reports the run"
else bad "could not verify absence of actions write permission"; fi
if grep -qxF "  cancel-in-progress: \${{ github.event_name == 'pull_request' }}" "$CI_YML"; then
  ok "a superseding push can still cancel the old head"
else
  bad "missing PR concurrency cancellation"
fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
