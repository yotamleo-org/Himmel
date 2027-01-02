#!/usr/bin/env bash
# Promise: a ticket is not begun before its planning level is known, a large or risky one not without a plan that another model read, and a small one starts at once.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/fixture-tempdir.sh
. "$ROOT/scripts/lib/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$T"' EXIT

FAILED=0
eq() { if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1: want [$2] got [$3]"; FAILED=1; fi; }
has() { case "$3" in *"$2"*) echo "PASS: $1" ;; *) echo "FAIL: $1: [$2] not in [$3]"; FAILED=1 ;; esac; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR TRACKER FORGE TICKET_ID_PATTERN TICKET_ID_REQUIRED JIRA_PROJECT_KEY TRACKER_STORE HIMMEL_PROFILE HANDOVER_DIR USER_SLUG HIMMEL_PLAN_GATE
mkdir "$T/home" "$T/config"
export HOME="$T/home" HIMMEL_CONFIG_DIR="$T/config" HIMMELCTL_CACHE_DIR="$T/cache" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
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
comments() { ctl ticket get "$1"; }
plan() { rc_of ctl plan "$@"; }
small=(--lines 20 --two-writers no --loss no --new no src/player.js)

a=$(new 'The player falls through the floor')
eq "begun without a level: refused" 3 "$(rc_of ctl ticket status "$a" 'In Progress')"
has "and it names the command" "himmelctl plan start $a" "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$a")"
eq "a question left out is an error" 2 "$(plan start "$a" --lines 20 --two-writers no --loss no src/player.js)"
eq "small: goes on" 0 "$(plan start "$a" "${small[@]}")"
has "small: says so" 'Level 1' "$(cat "$T/out")"
eq "small: the ticket is in progress" 'In Progress' "$(status "$a")"
ctl ticket status "$a" 'In Review' > /dev/null
eq "sent back from review: not asked twice" 0 "$(rc_of ctl ticket status "$a" 'In Progress')"

b=$(new 'Two players can save')
risky=(--lines 40 --two-writers yes --loss no --new yes src/save.js)
eq "two writers, no plan: stopped" 3 "$(plan start "$b" "${risky[@]}")"
has "level 2" 'Level 2: two programs write the same record' "$(cat "$T/out")"
has "it names a missing part" 'the part "Who else writes or reads it"' "$(cat "$T/out")"
has "something new: it asks for the try" 'the part "What the try showed"' "$(cat "$T/out")"
has "it asks for the reading" 'another model that read the plan once' "$(cat "$T/out")"
eq "and the ticket did not move" 'To Do' "$(status "$b")"
{
    for part in 'What the try showed' 'What and where' 'Who else writes or reads it' 'What is already there, and a stop half way' 'What we accept as not solved'; do
        printf '## %s\n\nThe text of this part.\n\n' "$part"
    done
    printf '## How it is shown\n'
} > "$T/page.md"
echo 'The second save can win over the first.' > "$T/reading.md"
eq "an empty part does not count" 3 "$(plan start "$b" "${risky[@]}" --page "$T/page.md" --reading "$T/reading.md" --reader some-model)"
has "only that part is missing" '- the part "How it is shown" of the plan' "$(grep '^- ' "$T/out")"
eq "and nothing else" 1 "$(grep -c '^- ' "$T/out")"
echo 'Two saves at once, both are there.' >> "$T/page.md"
eq "a plan nobody read does not count" 3 "$(plan start "$b" "${risky[@]}" --page "$T/page.md")"
eq "with plan and reading: goes on" 0 "$(plan start "$b" "${risky[@]}" --page "$T/page.md" --reading "$T/reading.md" --reader some-model)"
eq "the ticket is in progress" 'In Progress' "$(status "$b")"
has "the plan is on the ticket" 'Two saves at once' "$(comments "$b")"
has "and what the other model found" 'The second save can win' "$(comments "$b")"

c=$(new 'A large change')
large=(--lines 400 --two-writers no --loss yes --new no src/store.js)
eq "large with a loss, no plan: stopped" 3 "$(plan start "$c" "${large[@]}")"
has "level 3" 'Level 3' "$(cat "$T/out")"
eq "lower without a reason: refused" 2 "$(plan start "$c" "${large[@]}" --level 1)"
eq "lower with a reason: goes on" 0 "$(plan start "$c" "${large[@]}" --level 1 --because 'the lines are a moved table')"
has "the reason is on the ticket" 'the lines are a moved table' "$(comments "$c")"

git checkout -qb work
mkdir -p src tests
seq 30 > src/player.js
git add -A; git commit -qm small
eq "check: as small as planned" 0 "$(plan check "$a" --base main)"
seq 500 > tests/player.test.js
git add -A; git commit -qm tests
eq "check: tests do not count" 0 "$(plan check "$a" --base main)"
seq 300 > src/player.js
git add -A; git commit -qm grown
eq "check: larger than planned is stopped" 3 "$(plan check "$a" --base main)"
has "check: it says what was planned" 'planned as level 1' "$(cat "$T/out")"
eq "check: lowered by hand with a reason stays" 0 "$(plan check "$c" --base main)"
eq "check: without a main branch it asks for it" 2 "$(plan check "$a")"

d=$(new 'With the switch off')
eq "the switch is on by itself" on "$(ctl config list planning.gate --json | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0,"utf8")).rows[0].page.default)')"
eq "a third value is refused" 2 "$(rc_of ctl config set planning.gate maybe)"
ctl config set planning.gate off > /dev/null
has "the switch stands with the project" 'HIMMEL_PLAN_GATE=off' "$(cat .himmel/project.conf)"
eq "off: begun without a level" 0 "$(rc_of ctl ticket status "$d" 'In Progress')"
ctl config reset planning.gate > /dev/null
has "reset: it asks again" 'himmelctl plan start' "$(ctl ticket status "$(new 'Once more')" 'In Progress')"

exit "$FAILED"
