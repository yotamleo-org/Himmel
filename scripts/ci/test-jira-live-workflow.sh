#!/usr/bin/env bash
# scripts/ci/test-jira-live-workflow.sh -- the nightly Jira live job, run against a stand-in test runner.
# Promise: the Jira secrets reach only main's nightly job, which is green only when the live suite passed
# whole or no secret is set at all.
# shellcheck disable=SC2016  # the needles are literal workflow text
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$ROOT/scripts/lib/git-clean.sh" && git_env_scrub || exit 1
WFDIR="$ROOT/.github/workflows"
WF="$WFDIR/jira-live.yml"
JOB="$ROOT/scripts/ci/jira-live.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
WORK="$(tmpdir)" || exit 1
trap 'rm -rf "$WORK"' EXIT

STEPS="$(cat <<'YAML'
    steps:
      - uses: actions/checkout@SHA
        with:
          persist-credentials: false
      - uses: actions/setup-node@SHA
        with:
          node-version: 'V'
      - name: Build the Jira program
        working-directory: scripts/jira
        run: npm ci --ignore-scripts && npm run build
      - name: Run the live suite
        env:
          JIRA_BASE_URL: ${{ secrets.JIRA_BASE_URL }}
          JIRA_EMAIL: ${{ secrets.JIRA_EMAIL }}
          JIRA_API_TOKEN: ${{ secrets.JIRA_API_TOKEN }}
          JIRA_ALLOW_HOST: api.atlassian.com
        run: bash scripts/ci/jira-live.sh
YAML
)"

violations() {
  local s keys steps
  s="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$1")"
  block() { awk -v k="$1" '$0 ~ "^" k ":" { f = 1; print; next } f && /^[^[:space:]]/ { f = 0 } f' <<< "$s"; }

  keys="$(block on | sed -n -e 's/^on:[[:space:]]*\(..*\)$/inline:\1/p' -e 's/^  \([^[:space:]-][^:]*\):.*$/\1/p' | sort | tr '\n' ' ')"
  [ "$keys" = "schedule workflow_dispatch " ] || echo "triggers"
  keys="$(block jobs | sed -n 's/^  \([A-Za-z0-9_-]*\):[[:space:]]*$/\1/p' | tr '\n' ' ')"
  [ "$keys" = "live " ] || echo "one-job"
  grep -qx '    environment: jira-live' <<< "$s" || echo "environment"
  grep -q 'continue-on-error' <<< "$s" && echo "continue-on-error"
  grep -qx "    if: github.ref == 'refs/heads/main'" <<< "$s" || echo "main-only"
  [ "$(block permissions | tr -d ' ' | grep . | tr '\n' ' ')" = "permissions: contents:read " ] \
    && [ "$(grep -c 'permissions:' <<< "$s")" -eq 1 ] || echo "permissions"
  grep -qE '^    timeout-minutes: [0-9]+$' <<< "$s" || echo "timeout"
  [ "$(grep -c 'uses:' <<< "$s")" -eq 2 ] && grep -qE 'uses: actions/checkout@[0-9a-f]{40}$' <<< "$s" \
    && grep -qE 'uses: actions/setup-node@[0-9a-f]{40}$' <<< "$s" \
    && grep -qx '          persist-credentials: false' <<< "$s" && ! grep -qE '^[[:space:]]+(ref|repository):' <<< "$s" || echo "checkout"
  [ "$(grep -c 'secrets' <<< "$s")" -eq 3 ] \
    && grep -qxF '          JIRA_BASE_URL: ${{ secrets.JIRA_BASE_URL }}' <<< "$s" \
    && grep -qxF '          JIRA_EMAIL: ${{ secrets.JIRA_EMAIL }}' <<< "$s" \
    && grep -qxF '          JIRA_API_TOKEN: ${{ secrets.JIRA_API_TOKEN }}' <<< "$s" \
    && awk '/run: npm ci /{b=NR} /secrets\./ && !f {f=NR} END{exit !(b && f > b)}' <<< "$s" || echo "secret"
  [ "$(grep -E '^[[:space:]]+(- )?run:' <<< "$s")" = "        run: npm ci --ignore-scripts && npm run build
        run: bash scripts/ci/jira-live.sh" ] || echo "run"
  steps="$(sed -n '/^    steps:$/,$p' <<< "$s" | sed -e '/^[[:space:]]*$/d' -e 's/@[0-9a-f]\{40\}$/@SHA/' -e "s/node-version: '[0-9.]*'\$/node-version: 'V'/")"
  [ "$steps" = "$STEPS" ] || echo "steps"
}

others() {
  local f
  for f in "$1"/*.yml "$1"/*.yaml; do
    [ -f "$f" ] && [ "${f##*/}" != jira-live.yml ] || continue
    if grep -qiE 'jira-live|secrets\.JIRA_' <<< "$(sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*workflows:/d' "$f")"; then echo "$f"; fi
  done
}

got="$(violations "$WF")"
if [ -z "$got" ]; then ok "the workflow holds every rule"; else bad "workflow breaks: $got"; fi
got="$(others "$WFDIR")"
if [ -z "$got" ]; then ok "no other workflow names the environment or the secrets"; else bad "also named by: $got"; fi

caught() {
  if [ ! -s "$WORK/mutant.yml" ] || cmp -s "$WF" "$WORK/mutant.yml"; then bad "the case changed nothing: $2"; return; fi
  if grep -qx "$1" <<< "$(violations "$WORK/mutant.yml")"; then ok "caught: $2"; else bad "not caught: $2"; fi
}
mutant() {
  sed -e "$2" "$WF" > "$WORK/mutant.yml"
  caught "$1" "$3"
}
for t in pull_request pull_request_target push workflow_run; do
  mutant triggers "s/^  workflow_dispatch:\$/&\\
  $t:/" "a $t trigger"
done
mutant triggers 's/^on:$/on: [schedule, workflow_dispatch, pull_request]/' "an inline trigger list"
mutant environment '/^    environment: jira-live$/d' "the environment dropped"
mutant continue-on-error 's/^        run: bash .*$/&\
        continue-on-error: true/' "a failed step that stays green"
mutant main-only '/^    if: /d' "the main-only condition dropped"
mutant permissions 's/^  contents: read$/  contents: write/' "a write token"
mutant timeout '/timeout-minutes:/d' "the time limit dropped"
mutant checkout 's/@[0-9a-f]\{40\}.*$/@v7/' "an unpinned action"
mutant checkout 's/^          persist-credentials: false$/          ref: ${{ github.head_ref }}/' "a checkout of another ref"
mutant secret 's/^          JIRA_ALLOW_HOST: .*$/&\
          OTHER: ${{ secrets.OTHER }}/' "a fourth secret"
mutant secret 's/^    environment: jira-live$/&\
    env:\
      JIRA_API_TOKEN: ${{ secrets.JIRA_API_TOKEN }}/' "a secret handed to the whole job"
mutant run 's|run: bash scripts/ci/jira-live.sh|run: bash scripts/ci/jira-live.sh "$JIRA_API_TOKEN"|' "a secret as an argument"
mutant one-job 's/^jobs:$/&\
  extra:/' "a second job"
mutant steps 's/^      - name: Run the live suite$/&\
        if: false/' "a condition on the live step"
awk '/^        env:$/ { f = 1 } /^        run: bash/ { f = 0 } f { env = env $0 "\n"; next } { line[++n] = $0 }
  END { for (i = 1; i <= n; i++) { print line[i]; if (line[i] ~ /run: npm ci/) printf "%s", env } }' "$WF" > "$WORK/mutant.yml"
caught steps "the secrets handed to the build step"

mkdir -p "$WORK/wf" && cp "$WF" "$WORK/wf/"
for spelled in 'environment: Jira-Live' 'environment: "jira-live"' "environment: 'jira-live'" '"environment": jira-live'; do
  printf 'jobs:\n  j:\n    %s\n' "$spelled" > "$WORK/wf/other.yml"
  if [ -n "$(others "$WORK/wf")" ]; then ok "caught: a second workflow with $spelled"; else bad "not caught: a second workflow with $spelled"; fi
done

if grep -qxF 'jira-live' "$ROOT/scripts/ci/workflow-red-list.txt" \
    && grep -qE '^    workflows: \[.*\bjira-live\b' "$WFDIR/workflow-red.yml" \
    && grep -qx 'name: jira-live' "$WF"; then
  ok "a red run is reported by workflow-red"
else
  bad "jira-live is missing from workflow-red-list.txt or workflow-red.yml"
fi

echo "== trial with a stand-in test runner =="
mkdir -p "$WORK/tree/scripts/ci" "$WORK/tree/scripts/lib" "$WORK/tree/scripts/jira/node_modules/.bin"
cp "$JOB" "$WORK/tree/scripts/ci/" && cp "$ROOT/scripts/lib/prim.sh" "$WORK/tree/scripts/lib/" || exit 1
cat > "$WORK/tree/scripts/jira/node_modules/.bin/vitest" <<'STUB'
#!/usr/bin/env bash
printf 'live=%s project=%s conf=%s args=%s\n' "${JIRA_LIVE_TEST:-}" "${JIRA_LIVE_PROJECT:-}" \
  "$(cat "${HIMMEL_CONFIG_DIR:?}/himmel.conf")" "$*" > "$STUB_SEEN"
printf '%s\n' "$JIRA_API_TOKEN $JIRA_EMAIL" "${STUB_LOG:-}"
for a in "$@"; do case "$a" in --outputFile=*) [ -z "$STUB_RESULT" ] || printf '%s\n' "$STUB_RESULT" > "${a#*=}" ;; esac; done
exit "$STUB_RC"
STUB
chmod +x "$WORK/tree/scripts/jira/node_modules/.bin/vitest" || exit 1

TOKEN="FAKE-jira-token-0123456789"
MAIL="fake-person@example.invalid"
trial() {
  local url="$1" mail="$2" token="$3"
  STUB_RC="$4"
  STUB_RESULT="$5"
  rm -f "$WORK/seen" "$WORK/summary"
  GITHUB_STEP_SUMMARY="$WORK/summary" JIRA_BASE_URL="$url" JIRA_EMAIL="$mail" JIRA_API_TOKEN="$token" STUB_RC="$STUB_RC" STUB_RESULT="$STUB_RESULT" \
    STUB_SEEN="$WORK/seen" bash "$WORK/tree/scripts/ci/jira-live.sh" > "$WORK/out" 2>&1
  rc=$?
}
row() { if eval "$2"; then ok "$1"; else bad "$1 (rc $rc)"; cat "$WORK/out" >&2; fi; }
silent() { ! grep -qF -e "$TOKEN" -e "$MAIL" -e secret.example "$WORK/out"; }
url="https://secret.example/ex/jira/x"

green='{"numTotalTests":1,"numPassedTests":1,"testResults":[{"message":"","assertionResults":[{"status":"passed","title":"create","failureMessages":[]}]}]}'
red='{"numTotalTests":1,"numPassedTests":0,"testResults":[{"message":"","assertionResults":[{"status":"failed","title":"create","failureMessages":["jira: HTTP 401: fake-person@example.invalid FAKE-jira-token-0123456789 https://secret.example"]}]}]}'
slow='{"numTotalTests":1,"numPassedTests":0,"testResults":[{"message":"","assertionResults":[{"status":"failed","title":"create","duration":30012.7,"failureMessages":["TestTimeoutError: Test timed out in 30000ms.\nSee https://secret.example"]}]}]}'
wrong='{"numTotalTests":1,"numPassedTests":0,"testResults":[{"message":"","assertionResults":[{"status":"failed","title":"create","duration":812,"failureMessages":["AssertionError: expected FAKE-jira-token-0123456789 to be Test timed out in 5ms"]}]}]}'
skipped='{"numTotalTests":1,"numPassedTests":0,"testResults":[{"message":"","assertionResults":[{"status":"skipped","title":"create","failureMessages":[]}]}]}'
teardown='{"numTotalTests":1,"numPassedTests":1,"testResults":[{"message":"left behind HTEST-7 at https://secret.example HTTP 403","assertionResults":[{"status":"passed","title":"create","failureMessages":[]}]}]}'

trial "" "" "" 1 ""
row "no secrets: green, says not set up, nothing ran" '[ "$rc" -eq 0 ] && grep -q "jira-live: not set up" "$WORK/out" && [ ! -e "$WORK/seen" ]'
row "no secrets: the run summary opens with: no Jira test ran" 'grep -q "^No Jira test ran:" <<< "$(head -n 1 "$WORK/summary")"'
trial "$url" "$MAIL" "" 0 "$green"
row "one secret missing: red, names it, nothing ran" '[ "$rc" -eq 1 ] && grep -q "empty: JIRA_API_TOKEN$" "$WORK/out" && [ ! -e "$WORK/seen" ] && silent'
trial "$url" "$MAIL" "$TOKEN" 0 "$green"
row "all passed: green" '[ "$rc" -eq 0 ] && grep -qx "jira-live: passed create" "$WORK/out" && grep -qx "jira-live: PASS" "$WORK/out" && silent'
row "the live suite alone runs, switched on, against the test project" 'grep -q "^live=1 project=HTEST conf=JIRA_TEST_PROJECT=HTEST" "$WORK/seen" && grep -q " args=run live/jira-live.test.ts " "$WORK/seen"'
row "each case gets 30 seconds" 'grep -q " --testTimeout=30000 " "$WORK/seen"'
row "the clean-up gets 60 seconds, and its error reaches the log" 'grep -q " --hookTimeout=60000 --reporter=default " "$WORK/seen"'
row "the suite's write guard finds the address in the job's own config file" 'grep -q "^JIRA_BASE_URL=$url args=" "$WORK/seen"'
trial "$url" "$MAIL" "$TOKEN" 1 "$red"
row "a failed test: red, with the HTTP code and nothing else of the error" '[ "$rc" -eq 1 ] && grep -qx "jira-live: failed create (HTTP 401)" "$WORK/out" && silent'
trial "$url" "$MAIL" "$TOKEN" 1 "$slow"
row "a case past its time: red, says so, with its time" '[ "$rc" -eq 1 ] && grep -qxF "jira-live: failed create (ran out of time) [30012 ms]" "$WORK/out" && silent'
trial "$url" "$MAIL" "$TOKEN" 1 "$wrong"
row "a wrong value: red, says so, and not that time ran out" '[ "$rc" -eq 1 ] && grep -qxF "jira-live: failed create (wrong value) [812 ms]" "$WORK/out" && silent'
trial "$url" "$MAIL" "$TOKEN" 0 "$skipped"
row "a skipped suite is red" '[ "$rc" -eq 1 ] && ! grep -q "jira-live: PASS" "$WORK/out"'
trial "$url" "$MAIL" "$TOKEN" 1 "$teardown"
row "a failed teardown is red and names the issue left" '[ "$rc" -eq 1 ] && grep -qx "jira-live: setup or teardown failed (HTEST-7, HTTP 403)" "$WORK/out" && silent'
export STUB_LOG="Error: Hook timed out in 60000ms. https://secret.example"
trial "$url" "$MAIL" "$TOKEN" 1 "$green"
row "a clean-up of the test group past its time: red, says so" '[ "$rc" -eq 1 ] && grep -qx "jira-live: every test passed, then setup or teardown ran out of time" "$WORK/out" && silent'
STUB_LOG="Error: live teardown left behind: HTEST-7: HTTP 403 at https://secret.example"
trial "$url" "$MAIL" "$TOKEN" 1 "$green"
row "a failed clean-up of the test group: red, names the issue and the code" '[ "$rc" -eq 1 ] && grep -qx "jira-live: every test passed, then the run failed outside the tests HTEST-7 HTTP 403" "$WORK/out" && silent'
unset STUB_LOG
trial "$url" "$MAIL" "$TOKEN" 1 ""
row "no result at all is red" '[ "$rc" -eq 1 ] && grep -q "no readable result" "$WORK/out" && silent'

echo
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed." >&2; exit 1; fi
echo "all passed."
