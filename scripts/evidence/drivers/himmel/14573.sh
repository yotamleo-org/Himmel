#!/usr/bin/env bash
# evidence: the live Jira job gives each case 30 seconds, and its public log tells a case that ran out of time from one that read a wrong value, each with its time; both stay red
# verify: fix
# mutate: scripts/ci/jira-live.sh::elif startswith("AssertionError")
# not-shown: a run against the real Jira, and whether 30 seconds is enough there; only main's nightly job holds the sign-in
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-14573.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

bin="$w/tree/scripts/jira/node_modules/.bin"
mkdir -p "$bin" "$w/tree/scripts/ci" "$w/tree/scripts/lib" || fail "no scratch tree"
cp "$repo/scripts/ci/jira-live.sh" "$w/tree/scripts/ci/" || fail "no job script"
cp "$repo/scripts/lib/prim.sh" "$w/tree/scripts/lib/" || fail "no library"

cat > "$w/result.json" <<'JSON'
{"numTotalTests":2,"numPassedTests":0,"testResults":[{"message":"","assertionResults":[
{"status":"failed","title":"slow case","duration":30012,"failureMessages":["TestTimeoutError: Test timed out in 30000ms."]},
{"status":"failed","title":"wrong case","duration":812,"failureMessages":["AssertionError: expected Medium to be Highest"]}]}]}
JSON
cat > "$bin/vitest" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB_DIR/args"
for a in "$@"; do case "$a" in --outputFile=*) cp "$STUB_DIR/result.json" "${a#*=}" ;; esac; done
exit 1
STUB
chmod +x "$bin/vitest" || fail "no stand-in runner"

rc=0
STUB_DIR="$w" JIRA_BASE_URL=x JIRA_EMAIL=x JIRA_API_TOKEN=x bash "$w/tree/scripts/ci/jira-live.sh" > "$w/out" 2>&1 || rc=$?
cat "$w/out"

[ "$rc" = 1 ] || fail "a failed run is not red (exit $rc)"
grep -q -- ' --testTimeout=30000 ' "$w/args" || fail "the runner gets no 30 second limit"
grep -qxF 'jira-live: failed slow case (ran out of time) [30012 ms]' "$w/out" || fail "a case past its time is not told"
grep -qxF 'jira-live: failed wrong case (wrong value) [812 ms]' "$w/out" || fail "a wrong value is not told"
echo "EVIDENCE-CLAIM holds"
