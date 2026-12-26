#!/usr/bin/env bash
# Tests: scripts/jira/reconcile-backlog-cadence.sh
# Promise: weekly backlog reconciliation cadence runs reconcile-backlog.mjs read-only, publishes reports atomically, and arms or disarms safely without disturbing other cron entries.
# shellcheck disable=SC2016,SC2034
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
CAD="$HERE/reconcile-backlog-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:?}/reconcile-backlog-cadence-test.XXXXXX")" || { echo "test-reconcile-backlog-cadence: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

command -v node >/dev/null 2>&1 || { echo "SKIP test-reconcile-backlog-cadence: node not on PATH"; exit 0; }
[ -f "$CAD" ] || { fail "reconcile-backlog-cadence.sh is present"; echo "reconcile-backlog-cadence: $PASS passed, $FAIL failed"; exit 1; }

STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/home" "$TMP/out"
export HOME="$TMP/home"
cat >"$STUB/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -s "$TMP/tab" ] && { cat "$TMP/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat >"$TMP/tab"
EOF
chmod +x "$STUB/crontab"

cat >"$STUB/reconcile-stub.mjs" <<'EOF'
import { writeFileSync } from 'node:fs';
const args = process.argv.slice(2);
if (process.env.STUB_ARGS_LOG) writeFileSync(process.env.STUB_ARGS_LOG, args.join(' ') + '\n');
if (args.includes('--apply')) {
  process.stderr.write('refused: cadence must be read-only\n');
  process.exit(9);
}
if (process.env.STUB_RC && process.env.STUB_RC !== '0') {
  process.stderr.write('simulated reconcile error\n');
  process.exit(Number(process.env.STUB_RC));
}
if (process.env.STUB_BAD_SUMMARY) {
  console.log('not-json');
  process.exit(0);
}
const total = process.env.STUB_TOTAL ? Number(process.env.STUB_TOTAL) : 2;
console.log(JSON.stringify({ key: 'PROJ-101', disposition: 'CLOSE', reason: 'merged commit' }));
console.log(JSON.stringify({ key: 'PROJ-102', disposition: 'RESCOPE', reason: 'observable outcome (repo setting)' }));
console.log(JSON.stringify({ summary: true, mode: 'dry-run', total, counts: { CLOSE: 1, RESCOPE: 1, 'STALE-PREMISE': 0, LEAVE: 0 }, acted: total, failed: 0, closed: 0, maxClose: null }));
EOF

export RECONCILE_CRONTAB="$STUB/crontab" RECONCILE_RUNNER_DIR="$TMP/runner" RECONCILE_OUT_DIR="$TMP/out" RECONCILE_MJS="$STUB/reconcile-stub.mjs" RECONCILE_ALLOW_MISSING_PRIMARY_SCRIPT=1
export STUB_ARGS_LOG="$TMP/reconcile.args"
unset JIRA_PROJECT_KEY STUB_RC STUB_TOTAL STUB_BAD_SUMMARY

bash "$CAD" status >"$TMP/st0.out" 2>&1
check "status before arming reads not armed" 'grep -q "^not armed  HIMMEL-BacklogReconcile" "$TMP/st0.out"'
bash "$CAD" arm >/dev/null 2>&1; rc=$?
check "arm without --project or JIRA_PROJECT_KEY exits 1" '[ "$rc" = 1 ]'
bash "$CAD" arm --project PROJ --dry-run >"$TMP/dry.out" 2>&1
check "arm --dry-run writes nothing" '[ ! -s "$TMP/tab" ] && [ ! -e "$TMP/runner" ] && grep -q "DRY reconcile-backlog-cadence" "$TMP/dry.out"'
bash "$CAD" arm --project --dry-run >/dev/null 2>&1; rc=$?
check "arm --project --dry-run exits 1 and leaves the crontab untouched" '[ "$rc" = 1 ] && [ ! -s "$TMP/tab" ] && [ ! -e "$TMP/runner" ]'
printf '0 5 * * 0 /bin/true # HIMMEL-BacklogReconcile-Preview\n\n# keep blank line above\n' >"$TMP/tab"
bash "$CAD" arm --project PROJ >"$TMP/arm0.out" 2>&1
check "arm defaults to Monday 07:00 and preserves sibling entries and blank lines" '[ "$(grep -cE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab")" = 1 ] && grep -q "^00 07 \* \* 1 " "$TMP/tab" && grep -q "# HIMMEL-BacklogReconcile-Preview$" "$TMP/tab" && grep -q "^$" "$TMP/tab"'
check "arm writes an executable runner with RECONCILE_OUT_DIR, --project PROJ and default --limit 10000" '[ -x "$TMP/runner/reconcile-backlog-cadence.sh" ] && grep -q " run --project PROJ --limit 10000 " "$TMP/runner/reconcile-backlog-cadence.sh" && grep -q "RECONCILE_OUT_DIR=" "$TMP/runner/reconcile-backlog-cadence.sh" && grep -q "\[exit rc=" "$TMP/runner/reconcile-backlog-cadence.sh"'
bash "$CAD" status >"$TMP/st1.out" 2>&1
check "status after arming reads ARMED with the cron fields" 'grep -q "^ARMED      HIMMEL-BacklogReconcile (00 07 \* \* 1)" "$TMP/st1.out"'
bash "$CAD" arm --project PROJ >"$TMP/arm1.out" 2>&1; rc=$?
check "a second arm exits 3 and leaves one entry" '[ "$rc" = 3 ] && [ "$(grep -cE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab")" = 1 ]'
bash "$CAD" arm --project PROJ --force --day 3 --time 08:30 --limit 25000 >"$TMP/arm2.out" 2>&1
check "arm --force replaces the entry on the chosen day, time and --limit while keeping blank lines" '[ "$(grep -cE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab")" = 1 ] && grep -q "^30 08 \* \* 3 " "$TMP/tab" && grep -q " --limit 25000 " "$TMP/runner/reconcile-backlog-cadence.sh" && grep -q "# HIMMEL-BacklogReconcile-Preview$" "$TMP/tab" && grep -q "^$" "$TMP/tab"'
cp "$TMP/runner/reconcile-backlog-cadence.sh" "$TMP/runner.before"
cp "$TMP/tab" "$TMP/tab.before"
ln -s "$TMP/no-such-dir/bak" "$TMP/runner/reconcile-backlog-cadence.sh.bak"
bash "$CAD" arm --project OTHER --force --day 4 --time 09:00 >"$TMP/armbak.out" 2>&1; rc=$?
rm -f "$TMP/runner/reconcile-backlog-cadence.sh.bak"
check "arm --force aborts with exit 4 and preserves runner and crontab when backup fails" '[ "$rc" = 4 ] && cmp -s "$TMP/runner/reconcile-backlog-cadence.sh" "$TMP/runner.before" && cmp -s "$TMP/tab" "$TMP/tab.before"'
bash "$CAD" arm --project PROJ --limit 0 >/dev/null 2>&1; rc=$?
check "arm --limit 0 exits 1" '[ "$rc" = 1 ]'
cat >"$STUB/crontab-race" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then
  if [ ! -f "$TMP/race.seen" ]; then : >"$TMP/race.seen"; echo "no crontab for test" >&2; exit 1; fi
  printf '00 07 * * 1 /bin/true # HIMMEL-BacklogReconcile\n'
  exit 0
fi
cat >"$TMP/race.tab"
EOF
chmod +x "$STUB/crontab-race"
RECONCILE_CRONTAB="$STUB/crontab-race" RECONCILE_RUNNER_DIR="$TMP/race-runner" bash "$CAD" arm --project PROJ >"$TMP/armrace.out" 2>&1; rc=$?
check "arm returns exit 3 when another arm races into crontab_locked_rmw" '[ "$rc" = 3 ] && grep -q "already armed" "$TMP/armrace.out"'
bash "$CAD" arm --project PROJ --day 9 >/dev/null 2>&1; rc=$?
check "arm --day 9 exits 1" '[ "$rc" = 1 ]'
bash "$CAD" arm --project PROJ --time 25:00 >/dev/null 2>&1; rc=$?
check "arm --time 25:00 exits 1" '[ "$rc" = 1 ]'
bash "$CAD" arm --bogus >/dev/null 2>&1; rc=$?
check "arm with an unknown argument exits 1" '[ "$rc" = 1 ]'

bash "$CAD" run >/dev/null 2>&1; rc=$?
check "run without --project or JIRA_PROJECT_KEY exits 1" '[ "$rc" = 1 ]'
bash "$CAD" run --project PROJ >"$TMP/run-def.out" 2>"$TMP/run-def.err"; rc=$?
check "run defaults to --limit 10000 and does not warn below limit" '[ "$rc" = 0 ] && grep -q -- "--dry-run --project PROJ --limit 10000" "$TMP/reconcile.args" && ! grep -q "WARN" "$TMP/run-def.err" && ! grep -q "truncated=true" "$TMP/run-def.out"'
bash "$CAD" run --project PROJ --limit 500 >"$TMP/run0.out" 2>&1; rc=$?
check "run invokes reconcile-backlog.mjs with --dry-run and never --apply" '[ "$rc" = 0 ] && grep -q -- "--dry-run --project PROJ --limit 500" "$TMP/reconcile.args" && ! grep -q -- "--apply" "$TMP/reconcile.args"'
check "run writes latest.jsonl with the proposal list and summary" '[ -s "$TMP/out/latest.jsonl" ] && grep -q "PROJ-101" "$TMP/out/latest.jsonl" && grep -q "PROJ-102" "$TMP/out/latest.jsonl" && grep -q "reconcile-backlog-cadence OK:" "$TMP/run0.out"'
STUB_TOTAL=500 bash "$CAD" run --project PROJ --limit 500 >"$TMP/run-trunc.out" 2>"$TMP/run-trunc.err"; rc=$?
check "run warns loudly on stderr and marks truncated=true when total reaches limit" '[ "$rc" = 0 ] && grep -q "WARN reconcile-backlog-cadence: read 500 tickets == limit 500" "$TMP/run-trunc.err" && grep -q "truncated=true" "$TMP/run-trunc.out"'
STUB_BAD_SUMMARY=1 bash "$CAD" run --project PROJ --limit 500 >"$TMP/run-badsum.out" 2>"$TMP/run-badsum.err"; rc=$?
check "run warns on stderr when summary total cannot be read" '[ "$rc" = 0 ] && grep -q "WARN reconcile-backlog-cadence:" "$TMP/run-badsum.err"'

cp "$TMP/out/latest.jsonl" "$TMP/latest.before"
STUB_RC=2 bash "$CAD" run --project PROJ >"$TMP/run1.out" 2>&1; rc=$?
check "a failing reconcile exits with its code and preserves latest.jsonl" '[ "$rc" = 2 ] && cmp -s "$TMP/out/latest.jsonl" "$TMP/latest.before"'
bash "$CAD" run --project PROJ --limit 0 >/dev/null 2>&1; rc=$?
check "run --limit 0 exits 1" '[ "$rc" = 1 ]'
bash "$CAD" run --bogus >/dev/null 2>&1; rc=$?
check "run with an unknown argument exits 1" '[ "$rc" = 1 ]'
bash "$CAD" run --project --limit >/dev/null 2>&1; rc=$?
check "run rejects option-like value after --project" '[ "$rc" = 1 ]'

RECONCILE_LIB="$HERE/reconcile-lib.mjs" node -e '
import(process.env.RECONCILE_LIB).then(({ classifyTicket }) => {
  const res = classifyTicket({
    key: "PROJ-3218",
    issueType: "Task",
    status: "To Do",
    targetStatus: "Done",
    commentBodies: [],
    hygieneKeys: new Set(),
    subjectCommits: [{ sha: "abc1234", date: "2026-10-01", subject: "feat: [PROJ-3218] wire config" }],
    bodyOnlyCommits: [],
    description: "Acceptance criterion: verify the repo setting is enabled in GitHub.",
  });
  if (res.disposition !== "RESCOPE") { console.error("expected RESCOPE, got " + res.disposition); process.exit(1); }
});
' >"$TMP/outcome.out" 2>&1; rc=$?
check "observable-outcome ticket with commit evidence alone is proposed as RESCOPE, never CLOSE" '[ "$rc" = 0 ]'

mkdir -p "$TMP/runner"
printf '[fired 2026-11-09 07:00:00]\nstub\n[exit rc=0]\n' >"$TMP/runner/reconcile-backlog-cadence.log"
bash "$CAD" status >"$TMP/st2.out" 2>&1
check "status prints the run log line" 'grep -qE "^  run log    .*reconcile-backlog-cadence.log \(last write: [0-9-]+ [0-9:]+\)$" "$TMP/st2.out" && grep -q "^             last line: \[exit rc=0\]$" "$TMP/st2.out"'

bash "$CAD" disarm --dryrun >/dev/null 2>&1; rc=$?
check "disarm with unknown flag exits 1 and keeps entry" '[ "$rc" = 1 ] && grep -qE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab"'
bash "$CAD" disarm --dry-run >"$TMP/disdry.out" 2>&1; rc=$?
check "disarm --dry-run exits 0, previews, and keeps the entry" '[ "$rc" = 0 ] && grep -q "DRY reconcile-backlog-cadence" "$TMP/disdry.out" && grep -qE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab"'
bash "$CAD" disarm >"$TMP/dis0.out" 2>&1; rc=$?
check "disarm removes only the exact-tagged entry and the runner while keeping blank lines" '[ "$rc" = 0 ] && ! grep -qE "[[:space:]]# HIMMEL-BacklogReconcile$" "$TMP/tab" && grep -q "# HIMMEL-BacklogReconcile-Preview$" "$TMP/tab" && grep -q "^$" "$TMP/tab" && [ ! -e "$TMP/runner/reconcile-backlog-cadence.sh" ]'
RECONCILE_CRONTAB="$TMP/no-such-crontab" bash "$CAD" status >/dev/null 2>&1; rc=$?
check "status with missing crontab binary exits 2" '[ "$rc" = 2 ]'
bash "$CAD" disarm >"$TMP/dis1.out" 2>&1; rc=$?
check "disarm with nothing armed is a no-op that exits 0" '[ "$rc" = 0 ] && grep -q "nothing armed" "$TMP/dis1.out"'
printf '0 5 * * 0 /bin/true # HIMMEL-BacklogReconcile-Preview\n00 07 * * 1 /bin/true # HIMMEL-BacklogReconcile   \n' >"$TMP/tab"
bash "$CAD" status >"$TMP/st-ws.out" 2>&1
check "status sees an entry with trailing blanks" 'grep -q "^ARMED      HIMMEL-BacklogReconcile (00 07 \* \* 1)" "$TMP/st-ws.out"'
bash "$CAD" disarm >"$TMP/dis-ws.out" 2>&1; rc=$?
check "disarm removes an entry with trailing blanks while keeping sibling entry" '[ "$rc" = 0 ] && ! grep -qE "[[:space:]]# HIMMEL-BacklogReconcile[[:space:]]*$" "$TMP/tab" && grep -q "# HIMMEL-BacklogReconcile-Preview$" "$TMP/tab"'
bash "$CAD" bogus >/dev/null 2>&1; rc=$?
check "an unknown verb exits 1" '[ "$rc" = 1 ]'

echo "reconcile-backlog-cadence: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
