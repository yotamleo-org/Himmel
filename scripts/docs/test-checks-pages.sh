#!/usr/bin/env bash
# Promise: docs/what-holds-for-your-agent.md and docs/every-guardrail.md say what scripts/guardrails/checks.json says; a difference is noticed
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-checks-pages.mjs"
LIST=scripts/guardrails/checks.json
PAGE=docs/what-holds-for-your-agent.md
CARDS=docs/every-guardrail.md
# shellcheck source=../lib/fixture-tempdir.sh
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { fails=$((fails + 1)); echo "FAIL $1"; [ -z "${2:-}" ] || echo "     $2"; }

if out=$(node "$GEN" --check 2>&1); then ok 'the pages say what the list says'; else bad 'the pages say what the list says' "$out"; fi

mkdir -p "$TMP/docs" "$TMP/scripts/guardrails"
change() {
    cp "$ROOT/$PAGE" "$ROOT/$CARDS" "$TMP/docs/"
    node -e "const f=require('fs'),d=JSON.parse(f.readFileSync(process.argv[1],'utf8')),c=d.checks.find(c=>c.audience==='everybody');$1;f.writeFileSync(process.argv[2],JSON.stringify(d))" "$ROOT/$LIST" "$TMP/$LIST"
}
noticed() {
    change "$2"
    out=$(node "$GEN" --check --root "$TMP" 2>&1)
    case "$?:$out" in
        1:*"run: node scripts/docs/gen-checks-pages.mjs"*) ok "noticed: $1" ;;
        *) bad "noticed: $1" "$out"; return ;;
    esac
    if node "$GEN" --root "$TMP" && node "$GEN" --check --root "$TMP" && grep -qF -- "$3" "$TMP/${4:-$PAGE}"; then
        ok "written: $1"
    else
        bad "written: $1"
    fi
}
noticed 'another word for an agent' \
    "c.name='Sample';c.gives='It helps.';c.agents={claude:'yes',codex:'partly',antigravity:'if-switched-on',grok:'with-full-access'}" \
    '| **Sample.** It helps. | yes | partly | if switched on | with full access |'
noticed 'a new check' "d.checks.push({...c,name:'Brand new'})" '**Brand new.**'
noticed 'another limit' "c.limits='Only on Sundays.'" 'Only on Sundays.'
noticed 'another example on a card' "c.example='A sample day.'" '- **Example:** A sample day.' "$CARDS"
noticed 'a check that is switched on for a new user' "c=d.checks.find(c=>c.switch?.kind==='plugin');c.default='on';c.switch.key='sample'" \
    '/plugin disable sample' "$CARDS"

change "d.checks.push({...c,name:'Inside only',audience:'maintainers'})"
node "$GEN" --root "$TMP"
if ! grep -qF 'Inside only' "$TMP/$PAGE" && grep -qFx '#### Inside only' "$TMP/$CARDS"; then
    ok "a check for Himmel's own work stands only in the folded part"
else
    bad "a check for Himmel's own work stands only in the folded part"
fi

change "c.agents.grok='maybe'"
out=$(node "$GEN" --root "$TMP" 2>&1)
case "$?:$out" in
    1:*'unknown word for grok: maybe'*) ok 'an unknown word is refused' ;;
    *) bad 'an unknown word is refused' "$out" ;;
esac

[ "$fails" -eq 0 ] || { echo "test-checks-pages: $fails failed"; exit 1; }
echo 'test-checks-pages: all passed'
