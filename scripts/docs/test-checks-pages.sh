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
noticed 'a check that is switched on for a new user' "c.default='on';c.switch={kind:'plugin',key:'sample'}" \
    '/plugin disable sample' "$CARDS"
# shellcheck disable=SC2016 # the backticks are Markdown
noticed 'a check that the environment switches on' "c.default='off';c.switch={kind:'env',keys:['SAMPLE']}" \
    '- **For a new user:** off. Start the agent with `SAMPLE=1` to switch it on for that session.' "$CARDS"
# shellcheck disable=SC2016
noticed 'a check that the environment switches off' "c.default='on';c.switch={kind:'env',keys:['SAMPLE']}" \
    '- **For a new user:** on. Start the agent with `SAMPLE=1` to switch it off for that session.' "$CARDS"

change "d.checks.push({...c,name:'Inside only',audience:'maintainers'})"
node "$GEN" --root "$TMP"
if ! grep -qF 'Inside only' "$TMP/$PAGE" && grep -qFx '#### Inside only' "$TMP/$CARDS"; then
    ok "a check for Himmel's own work stands only in the folded part"
else
    bad "a check for Himmel's own work stands only in the folded part"
fi

folded() {
    change "d.checks=[c,{...c,name:'Inside only',audience:'maintainers',default:'off',agents:{claude:'no',codex:'no',antigravity:'no',grok:'no'},switch:$2}]"
    node "$GEN" --root "$TMP"
    card=$(sed -n '/^#### Inside only$/,/^<\/details>$/p' "$TMP/$CARDS")
    if grep -qFx -- '- **Agents:** Claude no, Codex no, Gemini no, Grok no' <<<"$card" && grep -qFx -- "- **For a new user:** off. $3" <<<"$card"; then
        ok "a folded card has both lines: $1"
    else
        bad "a folded card has both lines: $1" "$card"
    fi
}
folded 'no switch' null 'It has no switch of its own.'
# shellcheck disable=SC2016 # the backticks are Markdown
folded 'a switch in the environment' "{kind:'env',keys:['SAMPLE_OK']}" \
    'In Himmel'"'"'s own project, start the agent with `SAMPLE_OK=1` to switch it off for that session.'

refused() {
    change "$2"
    out=$(node "$GEN" --root "$TMP" 2>&1)
    case "$?:$out" in
        1:*"$3"*) ok "refused: $1" ;;
        *) bad "refused: $1" "$out" ;;
    esac
}
refused 'an unknown word for an agent' "c.agents.grok='maybe'" 'unknown word for grok: maybe'
refused 'an unknown default' "c.id='sample';c.default='ask'" 'sample: unknown default: ask'
refused 'an unknown audience' "c.id='sample';c.audience='testers'" 'sample: unknown audience: testers'

[ "$fails" -eq 0 ] || { echo "test-checks-pages: $fails failed"; exit 1; }
echo 'test-checks-pages: all passed'
