#!/usr/bin/env bash
# verify: fix
# evidence: a list with a heading without a table, a note under a table and a skipped row number goes into the database and back; a list whose last row lacks its leading bar is refused as "table row out of reach"
# not-shown: the live store, identity checks, schema 1 recovery, concurrent writers, damaged copies and the Status page, which has its own Chromium journey
# mutate: scripts/state/order-tables.mjs::table row out of reach
set -uo pipefail

(
abort() { echo "setup: $1" >&2; exit 2; }
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
for tool in node jq gitleaks; do
    command -v "$tool" >/dev/null || abort "missing $tool"
done
. scripts/lib/prim.sh || abort "no prim.sh"
w="$(tmpdir)" || abort "no scratch directory"
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || abort "no scratch path"
mkdir "$w/home" || abort "no scratch home"
db="$w/source"
state() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$db" node scripts/state/himmel-state.mjs "$@"; }
state enable >/dev/null || abort "cannot start the fixture"
state export "$w/log" >/dev/null || abort "first export failed"
saved="$(state backup verified "$w/log")" || fail "verified backup failed"
file="$(jq -er '.file' <<<"$saved" 2>/dev/null)" || fail "no verified backup receipt"
[ -f "$file" ] || fail "the backup is missing"
echo "Saved a verified backup before the question."
state row open '{"type":"question","actor":"tester","role":"worker","level":1,"data":{"text":"Which port?"}}' >/dev/null || abort "question write failed"
state export "$w/log" >/dev/null || abort "second export failed"
head="$(jq -ser 'last.hash' "$w"/log/events-*.jsonl)" || abort "missing export head"
db="$w/restored"
recover() { state restore "$file" "$w/log" "$head"; }
recover >/dev/null 2>&1 || fail "the restore failed"
state row list '{"type":"question"}' | jq -e 'length == 1 and .[0].body.text == "Which port?"' >/dev/null || fail "the later question is missing"
state rebuild "$w/log" --json | jq -e '.live and .differences == 0' >/dev/null || fail "history differs"
echo "Recovered the later question. The complete export matches."
if recover >"$w/out" 2>&1; then fail "replaced an existing database"; fi
grep -q 'already exists' "$w/out" || fail "unexpected refusal"
echo "Refused to overwrite the recovered database."
) || exit $?

(
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/state/lines.mjs ] || fail "this revision has no order command"
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || exit 2
mkdir "$w/home" || exit 2
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || exit 2
printf '%s\n' '{"order":"order.md"}' > "$w/work-import.json"
cat > "$w/order.md" <<'ORDER'
## In front since Monday
- Drain first.
## In front: today
| # | What | Owner |
|---|---|---|
| 1 | Bind | desk |

Bound on Monday.
## Behind: tomorrow
| # | What | Owner |
|---|---|---|
| 4 | Print | desk |
| 7 | Fold | desk |
ORDER
cp "$w/order.md" "$w/initial" || exit 2
order() { node scripts/state/lines.mjs "$@"; }
order cutover "$w" --by first --owner desk > "$w/taken" || fail "cannot import the tables"
id="$(jq -er '.[1].id' "$w/taken")" || fail "missing second line"
order shift --front "$id" --owner mcp:printer --by first --why ready || fail "could not move the second line"
for turn in 1 2; do
    node scripts/state/import-work.mjs "$w" || fail "feed $turn failed"
done
cmp -s "$w/initial" "$w/order.md" || fail "file changed"
order show > "$w/order" || fail "cannot read the order"
jq -e --arg id "$id" 'length == 3 and (.[0] | .id == $id and .rank == 1 and .place == "front" and .owner == "mcp:printer" and .why == "ready")' "$w/order" || fail "wrong first line"
order rollback "$w" --by second > "$w/back" || fail "cannot export"
jq -es 'length == 2 and .[0] == .[1]' "$w/order" "$w/back" || fail "order changed on export"
grep -F '| 1 | Print |' "$w/order.md" || fail "moved line missing from file"
grep -Fx 'Bound on Monday.' "$w/order.md" || fail "the note under the table is gone"
mkdir "$w/second" || exit 2
printf '%s\n' '{"order":"order.md"}' > "$w/second/work-import.json"
cat > "$w/second/order.md" <<'ORDER'
## In front: today
| # | What | Owner |
|---|---|---|
| 1 | Bind | desk |
2 | Stray | desk
## Behind: tomorrow
| # | What | Owner |
|---|---|---|
| 3 | Print | desk |
ORDER
export HIMMEL_STATE_DB_DIR="$w/second-state"
node scripts/state/himmel-state.mjs enable >/dev/null || exit 2
if order cutover "$w/second" --by first --owner desk > "$w/refused" 2>&1; then fail "took a list with a row it cannot read"; fi
grep -F 'table row out of reach' "$w/refused" || fail "unexpected refusal"
) || exit $?

(
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
. scripts/lib/prim.sh || exit 2
w="$(tmpdir)" || exit 2
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || exit 2
mkdir "$w/home" || exit 2
run() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" T3_THREAD_ID=asker-thread "$@"; }
run node scripts/state/himmel-state.mjs enable >/dev/null || exit 2
run bash scripts/handover/chief-kit/row.sh ask implementation "Which port?" "Keep the current one" "proof" >/dev/null || fail "the question was not asked"
case "$(run bash scripts/handover/chief-kit/row.sh mine)" in *'Which port?'*) ;; *) fail "the asker cannot read the question" ;; esac
cat > "$w/rows.jsonl" <<'RUN'
{"id":"run-1","ev":"start","at":1700000000,"ticket":"DEMO-7","owner":"builder","suites":"test-a.sh","dirty":"no"}
{"id":"run-1","ev":"end","at":1700000010,"place":"boat","state":"red","rc":"1","results":"test-a.sh\tFAIL"}
RUN
run node scripts/state/import-runs.mjs "$w" || fail "the runner file was not imported"
case "$(run node scripts/state/himmel-state.mjs row list '{"type":"run","ticket":"DEMO-7"}')" in *'"state":"red"'*) ;; *) fail "the run is not listed by its ticket" ;; esac
echo "The same change keeps the question and lists the test run by its ticket."
) || exit $?

echo "EVIDENCE-CLAIM holds"
