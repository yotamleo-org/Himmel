#!/usr/bin/env bash
# verify: feature
# evidence: The armed crontab line of reconcile-backlog-cadence.sh starts the real reconciler read-only (CLOSE on commit match, RESCOPE on observable outcome, LEAVE without evidence), publishes latest.jsonl, and arm, status and disarm preserve foreign crontab lines.
# mutate: scripts/jira/reconcile-backlog-cadence.sh::"$NODE_BIN" "$RECONCILE_MJS" --dry-run --project "$project" --limit "$limit" >"$tmp"
# not-shown: live Jira API calls, real repository git history, host user crontab, and the cron daemon itself (the driver stands in Jira, commits and crontab in scratch storage and runs the armed crontab command with sh, https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/jira/reconcile-backlog-cadence.sh ] || fail "reconcile-backlog-cadence.sh is missing at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-3218.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/dist/commands" "$w/out" "$w/home" "$w/stub" "$w/runner" "$w/repo/scripts/jira" "$w/repo/scripts/lib" || fail "cannot prepare scratch directories"

cp scripts/jira/reconcile-backlog-cadence.sh scripts/jira/reconcile-backlog.mjs scripts/jira/reconcile-lib.mjs scripts/jira/reconcile-config.json "$w/repo/scripts/jira/" || fail "cannot stage jira scripts"
cp scripts/lib/crontab-locked-rmw.sh scripts/lib/prim.sh scripts/lib/test-run-guard scripts/lib/himmel-tmp.sh scripts/lib/is-main.mjs "$w/repo/scripts/lib/" || fail "cannot stage helper libraries"
git -C "$w/repo" init -q || fail "cannot initialize scratch git repo"

cat >"$w/stub/crontab" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then [ -s "$w/tab" ] && { cat "$w/tab"; exit 0; }; echo "no crontab for evidence" >&2; exit 1; fi
cat >"$w/tab"
EOF
chmod +x "$w/stub/crontab"
foreign_line="15 4 * * 0 /bin/true # foreign-weekly-job"
printf '%s\n' "$foreign_line" >"$w/tab"

cat >"$w/dist/package.json" <<'EOF'
{"type":"module"}
EOF
cat >"$w/dist/adf-render.js" <<'EOF'
export function adfToPlainText(doc) {
  if (!doc || !Array.isArray(doc.content)) return '';
  return doc.content
    .map((block) => (Array.isArray(block.content) ? block.content.map((n) => n.text ?? '').join('') : ''))
    .join('\n')
    .trim();
}
EOF
cat >"$w/dist/client.js" <<'EOF'
import { appendFileSync } from 'node:fs';
const ISSUES = [
  { key: 'PROJ-201', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
  { key: 'PROJ-202', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
  { key: 'PROJ-203', fields: { issuetype: { name: 'Task' }, status: { name: 'To Do' } } },
];
const DESCRIPTIONS = {
  'PROJ-201': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Wire the weekly report script.' }] }] },
  'PROJ-202': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Done when the live URL shows the new page.' }] }] },
  'PROJ-203': { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Open follow-up with no merged commits.' }] }] },
};
export async function request(method, path) {
  if (process.env.MLOG) appendFileSync(process.env.MLOG, `${method}\t${path}\n`);
  if (path.startsWith('/search/jql')) return { issues: ISSUES };
  const cm = path.match(/^\/issue\/([^/?]+)\/comment/);
  if (cm) return { comments: [], total: 0 };
  const dm = path.match(/^\/issue\/([^/?]+)\?fields=description$/);
  if (dm) return { fields: { description: DESCRIPTIONS[dm[1]] ?? null } };
  throw new Error(`unexpected Jira request: ${method} ${path}`);
}
EOF
cat >"$w/dist/commands/list.js" <<'EOF'
export async function searchAllIssues(jql, limit, req) {
  const res = await req('GET', `/search/jql?jql=${encodeURIComponent(jql)}&maxResults=${limit}`);
  const max = Number(limit);
  return Number.isFinite(max) && max > 0 ? res.issues.slice(0, max) : res.issues;
}
EOF
cat >"$w/dist/index.js" <<'EOF'
import { appendFileSync } from 'node:fs';
if (process.env.MLOG) appendFileSync(process.env.MLOG, `WRITE\t${process.argv.slice(2).join(' ')}\n`);
process.exit(1);
EOF
printf '2026-10-02\tfeat: [PROJ-202] wire repo config\n2026-10-01\tfeat: [PROJ-201] ship weekly report\n' >"$w/commits.tsv"
printf '#!/usr/bin/env bash\nexec node "$@" --jira-cli %q --commits-file %q\n' "$w/dist/index.js" "$w/commits.tsv" >"$w/node-wrap.sh"
chmod +x "$w/node-wrap.sh"

unset JIRA_PROJECT_KEY RECONCILE_MJS RECONCILE_NODE_BIN RECONCILE_CRONTAB RECONCILE_RUNNER_DIR RECONCILE_OUT_DIR

run_cad() {
  HOME="$w/home" HIMMEL_CRONTAB_LOCK="$w/crontab.lock" RECONCILE_CRONTAB="$w/stub/crontab" \
    RECONCILE_RUNNER_DIR="$w/runner" RECONCILE_OUT_DIR="$w/out" \
    bash "$w/repo/scripts/jira/reconcile-backlog-cadence.sh" "$@"
}

echo "1. Arm the weekly backlog report against a crontab stand-in with a foreign line."
run_cad arm --project HIMMEL >"$w/arm.out" 2>&1 || fail "arm failed"
grep -qF "$foreign_line" "$w/tab" || fail "foreign crontab line was lost on arm"
grep -qE '[[:space:]]# HIMMEL-BacklogReconcile$' "$w/tab" || fail "cadence entry missing after arm"
[ -x "$w/runner/reconcile-backlog-cadence.sh" ] || fail "runner script missing after arm"

run_cad status >"$w/st1.out" 2>&1 || fail "status after arm failed"
grep -q '^ARMED      HIMMEL-BacklogReconcile ' "$w/st1.out" || fail "status did not report ARMED"
echo "   After arm, status is ARMED, the runner exists, and the foreign crontab line is kept."

echo "2. Start the armed crontab command and check the read-only report."
HOME="$w/home" RECONCILE_NODE_BIN="$w/node-wrap.sh" MLOG="$w/methods.log" \
  sh -c "$(grep -E '[[:space:]]# HIMMEL-BacklogReconcile$' "$w/tab" | cut -d' ' -f6-)" >"$w/run.out" 2>&1
rc=$?
[ "$rc" -eq 0 ] || fail "crontab entry exited $rc"
[ "$(tail -n 1 "$w/runner/reconcile-backlog-cadence.log" 2>/dev/null)" = "[exit rc=0]" ] || fail "runner log did not end with [exit rc=0]"
[ -s "$w/out/latest.jsonl" ] || fail "latest report is empty after cadence run"

dated=""
dated_count=0
for f in "$w/out"/reconcile-*.jsonl; do
  [ -f "$f" ] || continue
  dated="$f"
  dated_count=$((dated_count + 1))
done
[ "$dated_count" -eq 1 ] || fail "expected 1 dated report file, found $dated_count"
cmp -s "$dated" "$w/out/latest.jsonl" || fail "dated report and latest file differ"

REPORT_PATH="$w/out/latest.jsonl" node --input-type=module -e '
import { readFileSync } from "node:fs";
const rows = readFileSync(process.env.REPORT_PATH, "utf8").trim().split("\n").map((l) => JSON.parse(l));
if (rows.length !== 4) { console.error("expected 4 lines"); process.exit(1); }
const byKey = Object.fromEntries(rows.slice(0, 3).map((r) => [r.key, r]));
const want = [
  ["PROJ-201", "CLOSE", "subject-match"],
  ["PROJ-202", "RESCOPE", "outcome-acceptance"],
  ["PROJ-203", "LEAVE", "no-evidence"],
];
for (const [key, disp, reason] of want) {
  const row = byKey[key];
  if (!row || row.disposition !== disp || row.reason !== reason) {
    console.error("wrong disposition for " + key);
    process.exit(1);
  }
}
const sum = rows[3];
if (sum.summary !== true || sum.mode !== "dry-run" || sum.total !== 3 || sum.acted !== 2 || sum.failed !== 0 || sum.closed !== 0 ||
    sum.counts?.CLOSE !== 1 || sum.counts?.RESCOPE !== 1 || sum.counts?.["STALE-PREMISE"] !== 0 || sum.counts?.LEAVE !== 1) {
  console.error("unexpected summary");
  process.exit(1);
}
' >"$w/verify.out" 2>&1 || fail "report dispositions did not match expected CLOSE, RESCOPE, LEAVE"

[ -s "$w/methods.log" ] || fail "Jira stand-in recorded no requests"
get_count="$(awk -F "$(printf '\t')" '$1 != "GET" { bad = 1 } END { if (bad || NR == 0) exit 1; print NR }' "$w/methods.log")" || fail "Jira stand-in saw a non-GET request"
echo "   Input has three open tickets, two with matching commits and one without."
echo "   The armed crontab line ran the real reconciler and the runner log ended with exit 0."
echo "   PROJ-201 is CLOSE, PROJ-202 is RESCOPE on its live URL outcome, and PROJ-203 is LEAVE."
echo "   The dated report and latest file match with 3 tickets in dry run mode."
echo "   The Jira stand-in saw $get_count GET requests and 0 writes."

echo "3. Disarm and confirm the entry and runner are removed."
run_cad disarm >"$w/disarm.out" 2>&1 || fail "disarm failed"
! grep -qE '[[:space:]]# HIMMEL-BacklogReconcile$' "$w/tab" || fail "cadence entry remained after disarm"
grep -qF "$foreign_line" "$w/tab" || fail "foreign crontab line was lost on disarm"
[ ! -e "$w/runner/reconcile-backlog-cadence.sh" ] || fail "runner script remained after disarm"

run_cad status >"$w/st2.out" 2>&1 || fail "status after disarm failed"
grep -q '^not armed  HIMMEL-BacklogReconcile$' "$w/st2.out" || fail "status did not report not armed"
echo "   After disarm, status is not armed, the runner is gone, and the foreign crontab line survived."

echo "EVIDENCE-CLAIM holds"
