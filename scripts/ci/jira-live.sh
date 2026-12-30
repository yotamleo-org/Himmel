#!/usr/bin/env bash
# scripts/ci/jira-live.sh -- the body of .github/workflows/jira-live.yml.
# The job log is public: only test titles, HTTP codes, test-project keys, case times and
# fixed words for why a case failed are printed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

missing=""
n=0
for v in JIRA_BASE_URL JIRA_EMAIL JIRA_API_TOKEN; do
  [ -n "${!v:-}" ] || { missing="$missing $v"; n=$((n + 1)); }
done
if [ "$n" -eq 3 ]; then
  echo "::notice::jira-live: not set up, no Jira test ran: none of the three secrets is set"
  echo "No Jira test ran: the live suite is not set up (none of the three secrets is set). This green is not a pass." >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit 0
fi
if [ "$n" -ne 0 ]; then
  echo "::error::jira-live: set up in part only, empty:$missing"
  exit 1
fi

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
out="$(tmpdir)" || exit 1
trap 'rm -rf "$out"' EXIT
printf 'JIRA_TEST_PROJECT=HTEST\nJIRA_BASE_URL=%s\n' "$JIRA_BASE_URL" > "$out/himmel.conf" || exit 1

cd "$ROOT/scripts/jira" || exit 1
JIRA_LIVE_TEST=1 JIRA_LIVE_PROJECT=HTEST HIMMEL_CONFIG_DIR="$out" \
  node_modules/.bin/vitest run live/jira-live.test.ts --testTimeout=30000 --reporter=json --outputFile="$out/result.json" > "$out/log" 2>&1
rc=$?

jq -r '
  def codes: [scan("HTTP [1-5][0-9][0-9]")];
  def note: unique | if length == 0 then "" else " (" + join(", ") + ")" end;
  def why: [ (.failureMessages // [])[]
      | if test("^([A-Za-z]*Error: )?Test timed out in [0-9]+ms") then " (ran out of time)"
        elif startswith("AssertionError") then " (wrong value)"
        else empty end ] | unique | add // "";
  (.testResults[].assertionResults[]
    | "jira-live: \(.status) \(.title)" + ((.failureMessages // []) | join(" ") | codes | note) + why
      + (if .duration then " [\(.duration | floor) ms]" else "" end)),
  (.testResults[] | select((.message // "") != "")
    | "jira-live: setup or teardown failed" + (.message | codes + [scan("HTEST-[0-9]+")] | note))
' "$out/result.json" || { echo "::error::jira-live: FAIL: the test runner left no readable result (exit $rc)"; exit 1; }

if [ "$rc" -eq 0 ] && jq -e '.numTotalTests > 0 and .numPassedTests == .numTotalTests' "$out/result.json" > /dev/null; then
  echo "jira-live: PASS"
  exit 0
fi
echo "::error::jira-live: FAIL (exit $rc)"
exit 1
