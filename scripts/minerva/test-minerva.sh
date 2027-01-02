#!/usr/bin/env bash
# Promise: a ticket is not begun before its level is known, a large or risky one not without a plan that another model read, and a small one starts at once.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/fixture-tempdir.sh
. "$ROOT/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$T"' EXIT

FAILED=0
eq() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: want [$2] got [$3]"; FAILED=1; fi; }
has() { case "$3" in *"$2"*) echo "PASS: $1" ;; *) echo "FAIL: $1: [$2] not in [$3]"; FAILED=1 ;; esac; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR TRACKER FORGE TICKET_ID_PATTERN TICKET_ID_REQUIRED JIRA_PROJECT_KEY HIMMEL_PROFILE HANDOVER_DIR USER_SLUG HIMMEL_MINERVA_GATE
mkdir "$T/home" "$T/config"
printf '#!/bin/sh\ncat "%s/open.json"\n' "$T" > "$T/gh"
chmod +x "$T/gh"
echo '[]' > "$T/open.json"
export HOME="$T/home" HIMMEL_CONFIG_DIR="$T/config" HIMMELCTL_CACHE_DIR="$T/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LUNA_CONFIG_PATH="$T/config/config.json" HIMMELCTL_OPERATOR_PROC="$ROOT/scripts/himmelctl/test/fixtures/operator-proc-clean" HIMMEL_CONFIG_AUDIT_ENV_FILE="$T/no.env" TRACKER_STORE="$T/store" GH_CMD="$T/gh"
git init -q -b main "$T/game"
cd "$T/game" || exit 1
git config user.name t; git config user.email t@example.invalid
mkdir .himmel
echo 'TRACKER=local' > .himmel/project.conf
git add -A; git commit -qm start

ctl() { node "$ROOT/scripts/himmelctl/bin.js" "$@" 2>&1; }
rc_of() { "$@" > "$T/out" 2>&1; echo $?; }
new() { ctl ticket new "$1"; }
status() { ctl ticket get "$1" | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0,"utf8")).status)'; }
comments() { cat "$T/store/$1.md"; }
minerva() { rc_of ctl minerva "$@"; }
said=(--check 'start the game and walk over the gap' --today 'the player falls')
small=(--lines 20 --two-writers no --undo yes --sure seen --new no "${said[@]}" src/player.js)

a=$(new 'The player falls through the floor')
eq "begun without a level: refused" 3 "$(rc_of ctl ticket status "$a" 'In Progress')"
has "and it names the command" "himmelctl minerva start $a" "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$a")"
eq "a question left out is an error" 2 "$(minerva start "$a" --lines 20 --two-writers no --undo yes --sure seen "${said[@]}" src/player.js)"
eq "a fault that nobody made happen is an error" 2 "$(minerva start "$a" --lines 20 --two-writers no --undo yes --sure seen --new no --check 'walk over the gap' src/player.js)"
eq "small: goes on" 0 "$(minerva start "$a" "${small[@]}")"
has "small: says so" 'Level 1' "$(cat "$T/out")"
eq "a project without such checks is told nothing about its upload" 0 "$(grep -c 'Before the upload' "$T/out")"
has "small: the check written down first is on the ticket" 'walk over the gap' "$(comments "$a")"
has "and a program can read it" '"today":"the player falls"' "$(ctl minerva show "$a")"
eq "small: the ticket is in progress" 'In Progress' "$(status "$a")"
ctl ticket status "$a" 'In Review' > /dev/null
eq "sent back from review: not asked twice" 0 "$(rc_of ctl ticket status "$a" 'In Progress')"

b=$(new 'Two players can save')
eq "two writers in a few lines: goes on" 0 "$(minerva start "$(new 'A word')" --lines 20 --two-writers yes --undo no --sure read --new no "${said[@]}" src/save.js)"
eq "a guess does not start" 3 "$(minerva start "$b" --lines 5 --two-writers no --undo yes --sure guess --new no "${said[@]}" src/save.js)"
has "it is told to look first" 'Read the code, or try' "$(cat "$T/out")"
risky=(--lines 60 --two-writers yes --undo yes --sure seen --new yes "${said[@]}" src/save.js)
eq "two writers, no plan: stopped" 3 "$(minerva start "$b" "${risky[@]}")"
has "level 2" 'Level 2: two programs write the same record' "$(cat "$T/out")"
has "it names a missing part" 'the part "Who else writes or reads it"' "$(cat "$T/out")"
has "something new: it asks for the try" 'the part "What the try showed"' "$(cat "$T/out")"
has "two writers: it asks for the model" 'the part "The model of the two writers"' "$(cat "$T/out")"
has "it asks for the reading" 'another model that read the plan once' "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$b")"
{
    for part in 'What the try showed' 'The model of the two writers' 'What and where' 'Who else writes or reads it' 'What is already there, and a stop half way' 'What we accept as not solved' 'The chart'; do
        printf '## %s\n\nThe text of this part.\n\n' "$part"
    done
    printf '## What could stop it later\n'
} > "$T/page.md"
echo 'The second save can win over the first.' > "$T/reading.md"
eq "an empty part does not count" 3 "$(minerva start "$b" "${risky[@]}" --page "$T/page.md" --reading "$T/reading.md" --reader some-model)"
has "only that part is missing" '- the part "What could stop it later" of the plan' "$(grep '^- ' "$T/out")"
eq "and nothing else" 1 "$(grep -c '^- ' "$T/out")"
echo 'Nothing that I can see.' >> "$T/page.md"
open=(--page "$T/page.md" --reading "$T/reading.md" --reader some-model)
echo '[{"number":7,"title":"Save faster","headRefName":"other","files":[{"path":"src/save.js"}]},{"number":8,"title":"Sounds","headRefName":"more","files":[{"path":"src/sound.js"}]}]' > "$T/open.json"
eq "another open change on the same file: stopped" 3 "$(minerva start "$b" "${risky[@]}" "${open[@]}")"
eq "it names that change and no other" '- under "What could stop it later": the open change #7 (Save faster) touches the same files; who goes first?' "$(grep '^- ' "$T/out")"
echo 'Two saves at once, both are there. #7 goes first.' >> "$T/page.md"
eq "a plan nobody read does not count" 3 "$(minerva start "$b" "${risky[@]}" --page "$T/page.md")"
eq "with plan and reading: goes on" 0 "$(minerva start "$b" "${risky[@]}" --page "$T/page.md" --reading "$T/reading.md" --reader some-model)"
eq "the ticket is in progress" 'In Progress' "$(status "$b")"
has "the plan is on the ticket" 'Two saves at once' "$(comments "$b")"
has "and what the other model found" 'The second save can win' "$(comments "$b")"

e=$(new 'The chief knows more')
eq "raised by hand: the plan is asked" 3 "$(minerva start "$e" "${small[@]}" --level 2)"
eq "raised by hand: stays raised without the word" 3 "$(minerva start "$e" "${small[@]}")"
eq "raised by hand: not begun" 3 "$(rc_of ctl ticket status "$e" 'In Progress')"
eq "raised by hand: lower needs a reason" 2 "$(minerva start "$e" "${small[@]}" --level 1)"
eq "raised by hand: with a reason it goes" 0 "$(minerva start "$e" "${small[@]}" --level 1 --because 'it was the wrong ticket')"

c=$(new 'A large change')
large=(--lines 400 --two-writers no --undo no --sure read --new no "${said[@]}" src/store.js)
eq "large and it cannot be undone, no plan: stopped" 3 "$(minerva start "$c" "${large[@]}")"
has "level 3" 'Level 3' "$(cat "$T/out")"
rm "$T/open.json"
minerva start "$c" "${large[@]}" > /dev/null
has "without an answer of GitHub it says so" 'GitHub gave no list' "$(cat "$T/out")"
eq "lower without a reason: refused" 2 "$(minerva start "$c" "${large[@]}" --level 1)"
eq "lower with a reason: goes on" 0 "$(minerva start "$c" "${large[@]}" --level 1 --because 'the lines are a moved table')"
has "the reason is on the ticket" 'the lines are a moved table' "$(comments "$c")"

eq "a large ticket of tests and docs only: goes on" 0 "$(minerva start "$(new 'More tests')" --lines 400 --two-writers no --undo yes --sure read --new no "${said[@]}" tests/a.test.js docs/a.md)"
eq "a ticket that is not there: fails" 1 "$(minerva start LOCAL-99 "${small[@]}")"
eq "and it is not taken for begun" 3 "$(rc_of ctl ticket status LOCAL-99 'In Progress')"

mkdir -p .github/workflows scripts/ci scripts/release
printf 'jobs:\n  x:\n    steps:\n      - with:\n          paths: |\n            src/**\n            !**/test-*\n' > .github/workflows/before-after.yml
printf '# guards\n^src/door[.]js$\n' > scripts/ci/ci-trust-paths.txt
echo '{"default":"internal","rows":[{"glob":"src/player.js","audience":"adopter"}]}' > scripts/release/audience.json
g=$(new 'The door opens twice')
eq "a small change that its upload will ask for more: goes on" 0 "$(minerva start "$g" "${small[@]}" src/door.js)"
has "it says at the start that a before and after is needed" '- a before and after (src/player.js changes): record how it is now' "$(cat "$T/out")"
has "and who has to read a guard file" '- a guard reader (src/door.js is a guard or trust file)' "$(cat "$T/out")"
has "and that a release note is needed" '- a release note (it touches what a user can notice)' "$(cat "$T/out")"
minerva start "$(new 'A test')" --lines 9 --two-writers no --undo yes --sure seen --new no "${said[@]}" src/test-door.js > /dev/null
eq "a test alone is asked for nothing" 0 "$(grep -c 'Before the upload' "$T/out")"
rm -r .github scripts

level() { node "$ROOT/scripts/minerva/level.mjs" <<< "$1" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0,"utf8")).level))'; }
eq "ten files of one folder are one place" 2 "$(level "{\"files\":[$(for i in 1 2 3 4 5 6 7 8 9; do printf '["src/%s.js",30],' "$i"; done)[\"src/10.js\",30]]}")"
eq "ten files of four folders are level 3" 3 "$(level "{\"files\":[$(for i in 1 2 3 4 5 6 7 8 9; do printf '["part%s/a.js",30],' "$((i % 4))"; done)[\"src/10.js\",30]]}")"

git checkout -qb work
mkdir -p src tests
seq 30 > src/player.js
git add -A; git commit -qm small
eq "check: as small as planned" 0 "$(minerva check "$a" --base main)"
seq 500 > tests/player.test.js
git add -A; git commit -qm tests
eq "check: tests do not count" 0 "$(minerva check "$a" --base main)"
seq 300 > src/player.js
git add -A; git commit -qm grown
eq "check: larger than planned is stopped" 3 "$(minerva check "$a" --base main)"
has "check: it says what was planned" 'planned as level 1' "$(cat "$T/out")"
eq "check: lowered by hand with a reason stays" 0 "$(minerva check "$c" --base main)"
eq "check: without a main branch it asks for it" 2 "$(minerva check "$a")"

d=$(new 'With the switch off')
eq "the switch is on by itself" on "$(ctl config list minerva.gate --json | grep "^{" | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0,"utf8")).rows[0].page.default)')"
eq "a third value is refused" 2 "$(rc_of ctl config set minerva.gate maybe)"
ctl config set minerva.gate off > /dev/null
has "the switch stands with the project" 'HIMMEL_MINERVA_GATE=off' "$(cat .himmel/project.conf)"
eq "off: begun without a level" 0 "$(rc_of ctl ticket status "$d" 'In Progress')"
f=$(new 'Off, and the worker asks')
eq "off: the worker's command asks nothing" 0 "$(minerva start "$f" src/player.js)"
eq "off: and begins the ticket" 'In Progress' "$(status "$f")"
ctl config reset minerva.gate > /dev/null
has "reset: it asks again" 'himmelctl minerva start' "$(ctl ticket status "$(new 'Once more')" 'In Progress')"

exit "$FAILED"
