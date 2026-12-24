#!/usr/bin/env bash
# evidence: a worker brief that gen-briefs.py writes gives the report-fault.sh command, and that command, taken from the brief, appends one row of each of the five kinds
# verify: fix
# mutate: scripts/handover/chief-kit/gen-briefs.py::faultsh=shlex.quote(
# not-shown: that a worker reads the line and runs it, macOS, and whether a live session asks permission for the command (https://code.claude.com/docs/en/permissions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
root="$PWD"
kit="$root/scripts/handover/chief-kit"
[ -f "$kit/gen-briefs.py" ] || fail "no gen-briefs.py at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-12452.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"

export HOME="$w/home"
mkdir -p "$HOME" "$w/repo" "$w/handovers" "$w/mirror" "$w/state"
: >"$w/state/status-events.jsonl"
ln -s "$root/scripts" "$w/repo/scripts" || fail "no scripts link"
unset HIMMEL_BUS_NAME HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_TICKET
export HIMMEL_CORE_CHECK_BATCH=off TICKET_STATUS_STATE_DIR="$w/state" GEN_BRIEFS_MIRROR="$w/mirror"
export BRIEF_LINT_MIRROR="$w/mirror"
skip=1
export GEN_BRIEFS_NO_WT_CHECK="$skip"

# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nmkdir -p "$PWD/.claude/worktrees/w"\n' >"$w/wt.sh"
printf '#!/usr/bin/env bash\nexit 1\n' >"$w/gh.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "$1" != round-status ] || echo "{\\"key\\":\\"$2\\",\\"spec\\":1,\\"plan\\":0,\\"writer\\":1,\\"next\\":\\"full\\",\\"why\\":\\"x\\"}"\n' >"$w/route.sh"
chmod +x "$w/wt.sh" "$w/gh.sh" "$w/route.sh"
cat >"$w/jira.js" <<'EOF'
const a = process.argv.slice(2);
const keys = () => a.slice(a.indexOf('--key') + 1);
if (a[1] === 'core-check') for (const k of keys()) console.log('NOT-CORE ' + k);
else if (a[1] === 'bucket-check') for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('IN ' + k + ' current=v1 via=mirror');
else if (a[0] === 'live-test') console.log('{"context":false,"own_keys":[],"test_project":null,"problem":"none","jira_configured":true}');
EOF
export GEN_BRIEFS_WORKTREE_CMD="$w/wt.sh" GEN_BRIEFS_GH_CMD="$w/gh.sh" GEN_BRIEFS_ROUTE_CMD="$w/route.sh"
export GEN_BRIEFS_JIRA_CLI="$w/jira.js" BRIEF_LINT_JIRA_CLI="$w/jira.js"

cat >"$w/workers.json" <<'EOF'
[{"label":"N901","completes":"yes","keys":["PROJ-9001"],"slug":"plain-fix","branch":"fix/x-9001","title":"a plain fix","desc":"fix the plain thing","why":"it is broken","prior":"none found (searched notes for the plain thing)","writes":"scripts/x/","scope":"`scripts/x/`","scope_short":"scripts/x","commit":"fix(x): [PROJ-9001] fix the plain thing"}]
EOF

python3 "$kit/gen-briefs.py" "$w/workers.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 \
    --chief chief-a --bucket "$w/bucket" --date 2026-10-08 --repo "$w/repo" \
    --handover-root "$w/handovers" --work-dir "$w/work" --deadline 1791475000 >"$w/gen.out" 2>&1 \
    || { sed "s|$w|W|g" "$w/gen.out"; fail "no brief was written"; }
brief="$(find "$w/bucket" -name 'PROJ-9001-*.md')"
[ -f "$brief" ] || fail "no brief was written"

# shellcheck disable=SC2016
cmd="$(grep -o '`bash [^`]*report-fault\.sh [^`]*`' "$brief" | tr -d '`')"
[ -n "$cmd" ] || fail "the brief gives no report-fault.sh command"
echo "1. the brief gives: ${cmd#*chief-kit/}"

export HIMMEL_AGENT_FAULTS_FILE="$w/faults.jsonl"
for k in safety-refusal guard-fp tool-silent env credential; do
    run="${cmd/<kind>/$k}"
    run="${run/<name>/probe}"
    run="${run/<one line>/one line}"
    bash -c "$run" || fail "the command from the brief was refused for kind $k"
done
rows="$(grep -c '"ticket":"PROJ-9001"' "$HIMMEL_AGENT_FAULTS_FILE")"
echo "2. rows written for the brief's ticket: $rows"
[ "$rows" = 5 ] || fail "want 5 rows"

echo "EVIDENCE-CLAIM holds"
