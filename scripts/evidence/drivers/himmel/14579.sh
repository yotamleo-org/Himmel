#!/usr/bin/env bash
# verify: feature
# evidence: the import makes one database row per judge paper, a second import writes nothing, and one query by head returns the answer and its open points
# mutate: scripts/state/verdicts.mjs::for (const row of rows) put.run(...valuesOf(row));
# not-shown: the paper writer adding the row (test-write-verdict.sh runs it), the real paper store, a live database
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/state/verdicts.mjs ] || fail "judge papers get no database row here: there is no scripts/state/verdicts.mjs"
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
mkdir -p "$w/home" "$w/papers/q1" || { echo "setup: no fixture folders"; exit 2; }
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/db"
unset TICKET_STATUS_STATE_DIR HIMMEL_JIRA_MIRROR

head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf '%s\n' '# VERDICT q1 - judge' '' 'written-at: 2026-01-02T03:04:05Z' '' '## Verdict' '' \
    "**NO-GO** for head \`$head\`." '' 'pr: 7' 'branch: feat/made-up' 'model: made-up-model' '' \
    'note: WHY NO-GO: the list is empty' 'leftover: ACME-12 the second list' > "$w/papers/q1/judge.md"

node scripts/state/himmel-state.mjs enable >/dev/null 2>&1 || { echo "setup: no sandbox database"; exit 2; }
first="$(node scripts/state/verdicts.mjs import "$w/papers" 2>&1)"
second="$(node scripts/state/verdicts.mjs import "$w/papers" 2>&1)"
echo "first import: $first"
echo "second import: $second"
found="$(node scripts/state/verdicts.mjs head "$head" 2>/dev/null | node -e '
    const rows = JSON.parse(require("fs").readFileSync(0, "utf8"));
    for (const r of rows) console.log(["PR", r.pr, r.verdict + ":", r.points.map((p) => p.kind + " " + p.state).join(", ")].join(" "));
    if (!rows.length) console.log("no paper");
')"
echo "lookup by head: $found"
[ "$first" = '{"written":1,"unchanged":0,"removed":0}' ] || fail "the first import did not write the one paper"
[ "$second" = '{"written":0,"unchanged":1,"removed":0}' ] || fail "the second import did not skip the unchanged paper"
[ "$found" = 'PR 7 NO-GO: why open, leftover filed' ] || fail "the lookup by head does not say what the paper says"
echo "EVIDENCE-CLAIM holds"
exit 0
