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

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR TRACKER FORGE TICKET_ID_PATTERN TICKET_ID_REQUIRED JIRA_PROJECT_KEY HIMMEL_PROFILE HANDOVER_DIR USER_SLUG HIMMEL_MINERVA_GATE HIMMEL_MINERVA_QUESTIONS HIMMEL_MINERVA_LINES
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
said=(--check 'start the game and walk over the gap' --today 'the player falls' --docs 'none, it does what the page says')
small=(--lines 20 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "seen: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" src/player.js)

a=$(new 'The player falls through the floor')
eq "begun without a level: refused" 3 "$(rc_of ctl ticket status "$a" 'In Progress')"
has "and it names the command" "himmelctl minerva start $a" "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$a")"
eq "a question left out is an error" 2 "$(minerva start "$a" --lines 20 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "seen: src/a.js:1" "${said[@]}" src/player.js)"
eq "a fault that nobody made happen is an error" 2 "$(minerva start "$a" --lines 20 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "seen: src/a.js:1" --new "no, read: src/a.js:1" --check 'walk over the gap' src/player.js)"
eq "small: goes on" 0 "$(minerva start "$a" "${small[@]}")"
has "small: says so" 'Level 1' "$(cat "$T/out")"
eq "a project without such checks is told nothing about its upload" 0 "$(grep -c 'Before the upload' "$T/out")"
has "small: the check written down first is on the ticket" 'walk over the gap' "$(comments "$a")"
has "what the answers rest on is on the ticket" 'does something stay wrong? no, read: src/a.js:1' "$(comments "$a")"
has "the docs answer is on the ticket" 'it does what the page says' "$(comments "$a")"
has "and a program can read it" '"today":"the player falls"' "$(ctl minerva show "$a")"
eq "small: the ticket is in progress" 'In Progress' "$(status "$a")"
ctl ticket status "$a" 'In Review' > /dev/null
eq "sent back from review: not asked twice" 0 "$(rc_of ctl ticket status "$a" 'In Progress')"

eq "an answer without what it rests on is an error" 2 "$(minerva start "$(new 'Bare')" "${small[@]}" --stays no)"
eq "nor does the word alone count" 2 "$(minerva start "$(new 'Word alone')" "${small[@]}" --stays 'no, read:')"
eq "nor a word that only begins with it" 2 "$(minerva start "$(new 'Read-only')" "${small[@]}" --stays 'no, read-only')"
has "and it shows the form" 'like "no, read: src/save.js:12"' "$(cat "$T/out")"
git init -q -b main "$T/fresh" && cp -R .himmel "$T/fresh/"
eq "a project without a first commit: it starts" 0 "$(cd "$T/fresh" && minerva start "$(new 'The first page')" "${small[@]}")"
eq "a guessed answer does not start" 3 "$(minerva start "$(new 'Guessed')" "${small[@]}" --stays 'no, assumed')"
has "and it names the question" 'does something stay wrong?" is a guess' "$(cat "$T/out")"
b=$(new 'Two players can save')
eq "two writers in a few lines: goes on" 0 "$(minerva start "$(new 'A word')" --lines 20 --same-time "yes, read: src/a.js:1" --stays "yes, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "read: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" src/save.js)"
eq "what is only assumed does not start" 3 "$(minerva start "$b" --lines 5 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis assumed --new "no, read: src/a.js:1" "${said[@]}" src/save.js)"
has "it is told to look first" 'read the code, or try' "$(cat "$T/out")"
risky=(--lines 60 --same-time "yes, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "seen: src/a.js:1" --new "yes, read: src/a.js:1" "${said[@]}" src/save.js)
eq "two writers, no plan: stopped" 3 "$(minerva start "$b" "${risky[@]}")"
has "level 2" 'Level 2: yes to "Can two things touch the same data' "$(cat "$T/out")"
has "it names a missing part" 'the part "Who else writes or reads it"' "$(cat "$T/out")"
has "something new: it asks for the try" 'the part "What the try showed"' "$(cat "$T/out")"
has "two writers: it asks for the model" 'the part "The model of the two that meet"' "$(cat "$T/out")"
has "it asks for the reading" 'another model that read the plan once' "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$b")"
{
    for part in 'What the try showed' 'The model of the two that meet' 'What and where' 'Who else writes or reads it' 'What is already there, and a stop half way' 'What we accept as not solved' 'The chart'; do
        printf '## %s\n\nThe text of this part.\n\n' "$part"
    done
    printf '## What this rests on\n\n- one save writes the file, read: src/save.js:3\n- two tabs can do it at once, I think so\n\n'
    printf '## What could stop it later\n'
} > "$T/page.md"
echo 'The second save can win over the first.' > "$T/reading.md"
eq "an empty part does not count" 3 "$(minerva start "$b" "${risky[@]}" --page "$T/page.md" --reading "$T/reading.md" --reader some-model)"
has "that part is missing" '- the part "What could stop it later" of the plan' "$(grep '^- ' "$T/out")"
has "and the claim that rests on nothing" 'look it up or try it, then write "seen: <what>" or "read: <place>": - two tabs can do it at once, I think so' "$(grep '^- ' "$T/out")"
eq "and nothing else" 2 "$(grep -c '^- ' "$T/out")"
sed 's/, I think so/, seen: two tabs, one save was lost/' "$T/page.md" > "$T/page2.md" && mv "$T/page2.md" "$T/page.md"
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
eq "raised by hand: the program comes to the same level" 3 "$(minerva start "$e" "${small[@]}" --level 2)"
eq "raised by hand: the same by itself" 3 "$(minerva start "$e" "${small[@]}" --lines 250)"
eq "raised by hand: still raised when it is small again" 3 "$(minerva start "$e" "${small[@]}")"
r=$(new 'The doors are heavy')
minerva start "$r" "${small[@]}" --level 3 > /dev/null
minerva start "$r" "${small[@]}" --level 2 --because 'two doors, not ten' > /dev/null
eq "raised by hand, then lowered by one: the plan is still asked" 3 "$(minerva start "$r" "${small[@]}")"
eq "others get something else: a plan from 50 lines on" 3 "$(minerva start "$(new 'Another start value')" "${small[@]}" --others "yes, read: src/a.js:1" --lines 60)"

c=$(new 'A large change')
large=(--lines 400 --same-time "yes, read: src/a.js:1" --stays "yes, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "read: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" src/store.js)
eq "large, and two can meet, no plan: stopped" 3 "$(minerva start "$c" "${large[@]}")"
has "level 3" 'Level 3' "$(cat "$T/out")"
rm "$T/open.json"
minerva start "$c" "${large[@]}" > /dev/null
has "without an answer of GitHub it says so" 'GitHub gave no list' "$(cat "$T/out")"
eq "lower without a reason: refused" 2 "$(minerva start "$c" "${large[@]}" --level 1)"
eq "lower with a reason: goes on" 0 "$(minerva start "$c" "${large[@]}" --level 1 --because 'the lines are a moved table')"
has "the reason is on the ticket" 'the lines are a moved table' "$(comments "$c")"

eq "a large ticket of tests and docs only: goes on" 0 "$(minerva start "$(new 'More tests')" --lines 400 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "read: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" tests/a.test.js docs/a.md)"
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
eq "a test alone: goes on" 0 "$(minerva start "$(new 'A test')" "${small[@]:0:${#small[@]}-1}" src/test-door.js)"
eq "a test alone is asked for nothing" 0 "$(grep -c 'Before the upload' "$T/out")"
rm -r .github scripts

level() { node "$ROOT/scripts/minerva/level.mjs" <<< "$1" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0,"utf8")).level))'; }
ten() { local i; printf '{"files":['; for i in 1 2 3 4 5 6 7 8 9; do printf '["%s/%s.js",30],' "$([ "${1:-}" = spread ] && echo "part$((i % 4))" || echo src)" "$i"; done; printf '["src/10.js",30]]}'; }
eq "ten files of one folder are one place" 2 "$(level "$(ten)")"
eq "ten files of four folders are level 3" 3 "$(level "$(ten spread)")"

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

git checkout -q main
git checkout -qb part
k=$(new 'A reminder at every save')
hook=("${small[@]:0:${#small[@]}-1}" scripts/hooks/after-save.sh)
four=(--often 'at each save, about 20 an hour, starts nothing' --nearest 'none, looked in scripts/hooks' --leaves 'nothing' --switched-on 'on with this change')
eq "a new hook: the questions that fit are asked" 2 "$(minerva start "$k" "${hook[@]}")"
has "and it names how often it runs" '--often' "$(cat "$T/out")"
eq "one of them left out is asked" 2 "$(minerva start "$k" "${hook[@]}" "${four[@]:2}")"
eq "answered in words: goes on" 0 "$(minerva start "$k" "${hook[@]}" "${four[@]}")"
has "the answer is on the ticket" 'none, looked in scripts/hooks' "$(comments "$k")"
eq "a new store: asked" 2 "$(minerva start "$(new 'Keep the scores')" "${hook[@]:0:${#hook[@]}-1}" db/schema/scores.sql)"
eq "but not how often it runs" 0 "$(grep -c -- '--often' "$T/out")"
l=$(new 'A reminder nobody named')
eq "a file that is no part of its own: not asked" 0 "$(minerva start "$l" "${small[@]}")"
mkdir -p scripts/hooks src/hooks
echo 'echo saved' > scripts/hooks/after-save.sh
git add -A; git commit -qm hook
eq "check: the answered questions are not asked again" 0 "$(minerva check "$k" --base main)"
eq "check: a new part that nobody named is asked" 3 "$(minerva check "$l" --base main)"
eq "and all four questions" 4 "$(grep -c '^- --' "$T/out")"
git checkout -qb moved
git mv scripts/hooks/after-save.sh scripts/after-save.sh
git commit -qm moved
mkdir -p scripts/hooks; git mv scripts/after-save.sh scripts/hooks/after-save.sh
echo 'save();' > src/hooks/use-save.js
git add -A; git commit -qm back
eq "check: a moved file and a folder of another kind ask nothing" 0 "$(minerva check "$l" --base HEAD~1)"
git checkout -q work

conf() { printf 'TRACKER=local\n%s\n' "$1" > .himmel/project.conf; }
mid=(--lines 60 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "yes, read: src/a.js:1" --basis "read: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" src/shop.js)
g=$(new 'The questions of this project')
conf 'HIMMEL_MINERVA_QUESTIONS=others=off; shop=stop: Does it touch the checkout?'
eq "a question switched off is not taken" 2 "$(minerva start "$g" "${mid[@]}" --shop "no, read: src/a.js:1")"
mid=(--lines 60 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --basis "read: src/a.js:1" --new "no, read: src/a.js:1" "${said[@]}" src/shop.js)
eq "a question of its own has to be answered" 2 "$(minerva start "$g" "${mid[@]}")"
has "and its words are shown" 'Does it touch the checkout?' "$(cat "$T/out")"
eq "its yes stops" 3 "$(minerva start "$g" "${mid[@]}" --shop "yes, read: src/a.js:1")"
eq "its no goes on" 0 "$(minerva start "$g" "${mid[@]}" --shop "no, read: src/a.js:1")"
conf 'HIMMEL_MINERVA_LINES=40 20'
eq "own numbers of lines: 60 is large here" 3 "$(minerva start "$g" "${mid[@]}" --others "no, read: src/a.js:1")"
conf 'HIMMEL_MINERVA_LINES=20 40'
eq "numbers the wrong way round: the start values count" 0 "$(minerva start "$g" "${mid[@]}" --others "no, read: src/a.js:1")"
has "and it is said" 'HIMMEL_MINERVA_LINES: "20 40" is not two numbers' "$(cat "$T/out")"
conf 'HIMMEL_MINERVA_QUESTIONS=often=off; nearest=off; leaves=off; switched-on=off'
eq "switched off: a new hook is not asked" 0 "$(minerva start "$(new 'Another hook')" "${hook[@]/after-save/before-save}")"
conf 'HIMMEL_MINERVA_QUESTIONS=stays=maybe; new=off'
eq "a wrong entry is left out, the others count" 0 "$(minerva start "$g" --lines 9 --same-time "no, read: src/a.js:1" --stays "no, read: src/a.js:1" --others "no, read: src/a.js:1" --basis "read: src/a.js:1" "${said[@]}" src/shop.js)"
has "and it is named" '"stays=maybe": "maybe" is none of' "$(cat "$T/out")"
conf ''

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
