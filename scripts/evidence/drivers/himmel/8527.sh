#!/usr/bin/env bash
# verify: feature
# evidence: an offline restore of a verified schema 2 backup includes a question asked after the backup, preserves the event history and refuses to replace the recovered database
# mutate: scripts/state/ledger.mjs::fs.linkSync(tmp, R.dbPath)
# not-shown: the station database, schema 1 recovery, concurrent writers and damaged copies (covered separately with fixtures)
set -uo pipefail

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
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/source"
state() { node scripts/state/himmel-state.mjs "$@"; }
state enable >/dev/null || abort "cannot start the fixture"
state export "$w/log" >/dev/null || abort "first export failed"
saved="$(state backup verified "$w/log")" || fail "verified backup failed"
file="$(jq -er '.file' <<<"$saved" 2>/dev/null)" || fail "no verified backup receipt"
[ -f "$file" ] || fail "the backup is missing"
echo "Saved a verified backup before the question."
state row open '{"type":"question","actor":"tester","role":"worker","level":1,"data":{"text":"Which port?"}}' >/dev/null || abort "question write failed"
state export "$w/log" >/dev/null || abort "second export failed"
head="$(jq -ser 'last.hash' "$w"/log/events-*.jsonl)" || abort "missing export head"
export HIMMEL_STATE_DB_DIR="$w/restored"
recover() { state restore "$file" "$w/log" "$head"; }
recover >/dev/null 2>&1 || fail "the restore failed"
state row list '{"type":"question"}' | jq -e 'length == 1 and .[0].body.text == "Which port?"' >/dev/null || fail "the later question is missing"
state rebuild "$w/log" --json | jq -e '.live and .differences == 0' >/dev/null || fail "history differs"
echo "Recovered the later question. The complete export matches."
if recover >"$w/out" 2>&1; then fail "replaced an existing database"; fi
grep -q 'already exists' "$w/out" || fail "unexpected refusal"
echo "Refused to overwrite the recovered database."
echo "EVIDENCE-CLAIM holds"
