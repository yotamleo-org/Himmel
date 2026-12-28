#!/usr/bin/env bash
# verify: feature
# evidence: After importing a work list, one merge names the ready row and the remaining wait on another row, including who owns each and what comes next.
# mutate: scripts/state/import-work.mjs::wakes: r.wakes
# not-shown: the live ledger, the protected merge caller and GitHub. The reader receives a synthetic merged title and number.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
scratch="${TMPDIR:?}/waits-$$"
mkdir -m 700 "$scratch" || exit 2
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch/home" HIMMEL_TMP_ROOT="$scratch" HIMMEL_STATE_DB_DIR="$scratch/db"
unset TICKET_STATUS_STATE_DIR HIMMEL_JIRA_MIRROR
mkdir "$HOME" || exit 2
project=HIMMEL  # env-literal-ok: fixture for the project prefix in a main ticket event
ticket="$project-7"
echo '{"ledger":"work.jsonl"}' >"$scratch/work-import.json" || { echo "setup failed writing the import config"; exit 2; }
cat >"$scratch/work.jsonl" <<ROWS || { echo "setup failed writing the work list"; exit 2; }
{"id":"L1","what":"Release","state":"waiting","owner":"Sam","next":"ship","wakes":"main:$ticket","ts":1768000000}
{"id":"L2","what":"Read","state":"waiting","owner":"","next":"check","wakes":"main:#42 + row:L1","ts":1768000000}
{"id":"L3","what":"Closed","state":"done","wakes":"main:#42","ts":1768000000}
ROWS
node scripts/state/himmel-state.mjs enable >/dev/null 2>&1 || { echo "setup failed creating state database"; exit 2; }
node scripts/state/import-work.mjs "$scratch" 2>/dev/null || { echo "setup failed importing list"; exit 2; }
echo "Merge 42 for $ticket"
[ -f scripts/state/merge-waits.mjs ] || fail "no reader for the imported waits"
out=$(node scripts/state/merge-waits.mjs --pr 42 --title "feat: [$ticket] finish" --contract yes --base main --repo org/app --origin org/app 2>/dev/null) || fail "cannot read the waits"
echo "$out"
[ "$out" = "ALL L1 Release | owner: Sam | next: ship | matched: main:$ticket
PART L2 Read | owner: empty | next: check | matched: main:#42 | left: row:L1" ] || fail "the ready row or remaining event is wrong"
echo "EVIDENCE-CLAIM holds"
