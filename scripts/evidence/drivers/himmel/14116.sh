#!/usr/bin/env bash
# evidence: lines.mjs heading, run by Node (https://nodejs.org/), writes the goal of the order of work into the state database: a second goal replaces the first, the history keeps both with who wrote them and why, and a goal without a reason is refused; with made-up rows, Bun (https://bun.com/docs/test) shows that the top of the first view names what is in front, what stepped back in the last two days and what is parked
# not-shown: the live state database, and the page drawn in a browser (the Playwright suite, https://playwright.dev, drives that with made-up rows)
# verify: feature
# tools: node bun
# mutate: scripts/state/db.mjs::const before = cur && { text: JSON.parse(cur.body).text };
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/config-ui/status-top.ts ] || fail "no top of the first view at this ref"
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-14116.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir "$w/home" || fail "no scratch directory"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || fail "no state database"

goal() { node scripts/state/lines.mjs heading "$@"; }
rows() { node scripts/state/himmel-state.mjs row "$1" '{"type":"heading"}' | node -e 'const f=require("fs").readFileSync(0,"utf8");console.log(JSON.parse(f).map((r)=>r.changes?r.actor+", "+r.why+": "+(r.changes[0].before?.text??"nothing")+" -> "+r.changes[0].after.text:r.body.text).join("\n"))'; }

goal "Phones first" --by chief --why asked || fail "the goal was not taken"
goal "Phones for everybody" --by other --why clearer || fail "the second goal was not taken"
if goal "No reason" --by chief >/dev/null 2>&1; then fail "a goal without a reason was taken"; fi
now="$(rows list)" || fail "the goal cannot be read back"
log="$(rows log)" || fail "the history cannot be read back"
printf 'now\n%s\nhistory\n%s\n' "$now" "$log"
[ "$now" = "Phones for everybody" ] || fail "the goal is not the last one written"
[ "$log" = "chief, asked: nothing -> Phones first
other, clearer: Phones first -> Phones for everybody" ] || fail "the history does not hold both goals"
(cd scripts/config-ui && bun test tests/status-top.test.ts 2>&1) || fail "a test of the top of the first view does not hold"
echo "EVIDENCE-CLAIM holds"
