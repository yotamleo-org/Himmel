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

REAL="$TMP/real"
mkdir -p "$REAL/dist/commands" "$REAL/out"
cat >"$REAL/dist/package.json" <<'EOF'
{"type":"module"}
EOF
cat >"$REAL/dist/adf-render.js" <<'EOF'
export function adfToPlainText(doc) {
  if (!doc || !Array.isArray(doc.content)) return '';
  return doc.content
    .map((block) => (Array.isArray(block.content) ? block.content.map((n) => n.text ?? '').join('') : ''))
    .join('\n')
    .trim();
}
EOF
cat >"$REAL/dist/client.js" <<'EOF'
import { appendFileSync } from 'node:fs';
const ISSUES = [
  { key: 'PROJ-201', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
  { key: 'PROJ-202', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
  { key: 'PROJ-203', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
];
const DESCRIPTIONS = {
  'PROJ-201': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Wire the weekly report script.' }] }] },
  'PROJ-202': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Acceptance criterion: verify the repo setting is enabled in GitHub.' }] }] },
  'PROJ-203': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Open follow-up with no merged commits.' }] }] },
};
export async function request(method, path) {
  if (process.env.JIRA_METHOD_LOG) appendFileSync(process.env.JIRA_METHOD_LOG, `${method}\t${path}\n`);
  if (path.startsWith('/search/jql')) return { issues: ISSUES };
  const cm = path.match(/^\/issue\/([^/?]+)\/comment/);
  if (cm) return { comments: [], total: 0 };
  const dm = path.match(/^\/issue\/([^/?]+)\?fields=description$/);
  if (dm) return { fields: { description: DESCRIPTIONS[dm[1]] ?? null } };
  throw new Error(`unexpected Jira request: ${method} ${path}`);
}
EOF
cat >"$REAL/dist/commands/list.js" <<'EOF'
export async function searchAllIssues(jql, limit, req) {
  const res = await req('GET', `/search/jql?jql=${encodeURIComponent(jql)}&maxResults=${limit}`);
  const max = Number(limit);
  return Number.isFinite(max) && max > 0 ? res.issues.slice(0, max) : res.issues;
}
EOF
cat >"$REAL/dist/index.js" <<'EOF'
import { appendFileSync } from 'node:fs';
if (process.env.JIRA_METHOD_LOG) appendFileSync(process.env.JIRA_METHOD_LOG, `WRITE\t${process.argv.slice(2).join(' ')}\n`);
process.exit(1);
EOF
printf '2026-10-02\tfeat: [PROJ-202] wire repo config\n2026-10-01\tfeat: [PROJ-201] ship weekly report\n' >"$REAL/commits.tsv"
printf '#!/usr/bin/env bash\nexec node "$@" --jira-cli %q --commits-file %q\n' "$REAL/dist/index.js" "$REAL/commits.tsv" >"$REAL/node-wrap.sh"
chmod +x "$REAL/node-wrap.sh"

(
  unset RECONCILE_MJS
  RECONCILE_NODE_BIN="$REAL/node-wrap.sh" RECONCILE_OUT_DIR="$REAL/out" JIRA_METHOD_LOG="$REAL/methods.log" \
    bash "$CAD" run --project HIMMEL
) >"$REAL/run.out" 2>"$REAL/run.err"; rc=$?
REAL_DATED=""
REAL_DATED_COUNT=0
for f in "$REAL/out"/reconcile-*.jsonl; do
  [ -f "$f" ] || continue
  REAL_DATED="$f"
  REAL_DATED_COUNT=$((REAL_DATED_COUNT + 1))
done
check "real reconciler run exits 0 and publishes dated report identical to latest.jsonl" '[ "$rc" = 0 ] && [ "$REAL_DATED_COUNT" = 1 ] && [ -s "$REAL/out/latest.jsonl" ] && cmp -s "$REAL_DATED" "$REAL/out/latest.jsonl" && grep -q "reconcile-backlog-cadence OK:" "$REAL/run.out" && ! grep -q "WARN" "$REAL/run.err"'
REAL_REPORT="$REAL/out/latest.jsonl" node --input-type=module -e '
import { readFileSync } from "node:fs";
const rows = readFileSync(process.env.REAL_REPORT, "utf8").trim().split("\n").map((l) => JSON.parse(l));
if (rows.length !== 4) { console.error("expected 4 lines, got " + rows.length); process.exit(1); }
const byKey = Object.fromEntries(rows.slice(0, 3).map((r) => [r.key, r]));
const want = [
  ["PROJ-201", "CLOSE", "subject-match"],
  ["PROJ-202", "RESCOPE", "outcome-acceptance"],
  ["PROJ-203", "LEAVE", "no-evidence"],
];
for (const [key, disp, reason] of want) {
  const row = byKey[key];
  if (!row || row.disposition !== disp || row.reason !== reason) {
    console.error(`mismatch for ${key}: ${JSON.stringify(row)}`);
    process.exit(1);
  }
}
const sum = rows[3];
if (sum.summary !== true || sum.mode !== "dry-run" || sum.total !== 3 || sum.acted !== 2 || sum.failed !== 0 || sum.closed !== 0 ||
    sum.counts?.CLOSE !== 1 || sum.counts?.RESCOPE !== 1 || sum.counts?.["STALE-PREMISE"] !== 0 || sum.counts?.LEAVE !== 1) {
  console.error(`unexpected summary: ${JSON.stringify(sum)}`);
  process.exit(1);
}
' >"$REAL/verify.out" 2>&1; rc=$?
check "real reconciler classifies PROJ-201 CLOSE, observable-outcome PROJ-202 RESCOPE (never CLOSE), and PROJ-203 LEAVE" '[ "$rc" = 0 ]'
awk -F "$(printf '\t')" '$1 != "GET" { bad = 1 } END { exit (bad || NR < 5) ? 1 : 0 }' "$REAL/methods.log" 2>/dev/null; methods_rc=$?
check "real reconciler sends only GET requests to the Jira stand-in and writes nothing" '[ -s "$REAL/methods.log" ] && [ "$methods_rc" = 0 ]'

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
