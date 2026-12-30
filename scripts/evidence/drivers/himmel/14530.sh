#!/usr/bin/env bash
# evidence: the suite chooser and the launch record give the same answers: sourced and imported files are found as before, and an earlier judge record or an unreadable log still refuses.
# verify: refactor
# mutate: scripts/cr/impacted-suites.sh::git grep -z -l -E -e "$src_tail" --and
# mutate: scripts/handover/launch-record.sh::taken=" role=judge
# not-shown: processor time, the number of program starts, a log that fails in the middle of a read, and macOS
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

lister="$PWD/scripts/cr/impacted-suites.sh"
record="$PWD/scripts/handover/launch-record.sh"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
work=$(mktemp -d "${TMPDIR:?}/ev-14530.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'chmod -R u+rw "$work"; rm -rf "$work"' EXIT
r="$work/repo"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t -C "$r" "$@"; }
put() { { mkdir -p "$r/$(dirname "$1")" && printf '%s\n' "$2" > "$r/$1"; } || fail "cannot write the fixture"; }

echo "1. the suite chooser"
{ mkdir -p "$r" && g init -q; } || fail "no fixture repository"
put scripts/lib/shared-dep.sh 'echo one'
for kind in plain midline unsourced comment; do
    put "scripts/test-$kind.sh" "bash scripts/kit/$kind.sh"
done
put scripts/kit/plain.sh 'dep="$kit/../lib/shared-dep.sh"
. "$dep"'
put scripts/kit/midline.sh 'dep="$kit/../lib/shared-dep.sh"
true && source "$dep"'
put scripts/kit/unsourced.sh 'dep="$kit/../lib/shared-dep.sh"
echo "$dep"'
put scripts/kit/comment.sh 'dep="$kit/../lib/shared-dep.sh"
# . "$dep"'
put lib/thing.mjs 'export const a = 1;'
put tests/named.test.mjs 'import { a } from "../lib/thing.mjs";'
put tests/required.test.js 'const a = require("../lib/thing.mjs");'
put tests/word.test.mjs 'const important = "thing"; // transforms'
{ g add -A && g commit -q -m seed; } || fail "cannot commit the fixture"
put scripts/lib/shared-dep.sh 'echo two'
put lib/thing.mjs 'export const a = 2;'
{ g add -A && g commit -q -m change; } || fail "cannot commit the change"
export HIMMEL_IMPACTED_MEMO=0
got=$(cd "$r" && bash "$lister" 'HEAD~1..HEAD' 2>"$work/err") || { cat "$work/err"; fail "the lister failed"; }
printf '%s\n' "$got" | sed 's/^/| /'
want='scripts/test-midline.sh
scripts/test-plain.sh
tests/named.test.mjs
tests/required.test.js'
[ "$got" = "$want" ] || fail "the suite list differs"

echo "2. the launch record"
sha=0123456789012345678901234567890123456789
pad=$(printf '%0180d' 0)
logs=""
fresh() {
    chmod -R u+rw "$work/cache" 2>/dev/null
    rm -rf "$work/cache"
    logs="$work/cache/launch-logs"
    mkdir -p "$logs" || fail "no log folder"
}
taken() { printf 'headed-arm-worker: profile=bare lane=claude-t3 model=m role=judge session=%s session_id=t3:mcp:launch:%s launched=x route_id=0a1b2c3d4e5f\n' "$1" "$1" > "$logs/$1.log"; }
ask() {
    out=$(HIMMELCTL_CACHE_DIR="$work/cache" bash "$record" new-judge bare claude-t3 judge t3:mcp:launch:new m 0a1b2c3d4e5f high --provider claude --head "$sha" --branch feat/demo 2>&1)
    rc=$?
    out=${out//"$work"/W}
    printf '| %s: exit %s %s\n' "$1" "$rc" "${out%%$'\n'*}"
}
wrote() { [ "$rc" = 0 ] && [ -z "$out" ] && [ -f "$logs/new-judge.log" ] || fail "$1: no record was written"; }
refused() { [ "$rc" = 2 ] && [ ! -e "$logs/new-judge.log" ] && [[ $out == *"$2"* ]] || fail "$1: not refused as before"; }

fresh; ask "no log"; wrote "no log"
fresh
for i in {1..900}; do printf 'role=worker\n' > "$logs/f$i-$pad.log" || fail "cannot write log $i"; done
ask "900 long names, no match"; wrote "900 long names"
rm "$logs/new-judge.log"
taken z-second; taken y-first
ask "two matches after 900 names"; refused "two matches" "record: W/cache/launch-logs/y-first.log (session_id=t3:mcp:launch:y-first)"
fresh; taken k-first
mkdir -p "$work/bin" || fail "no stub folder"
printf '#!/bin/sh\nexit 137\n' > "$work/bin/xargs" || fail "cannot write the stub"
chmod +x "$work/bin/xargs" || fail "cannot mark the stub"
PATH="$work/bin:$PATH" ask "batch search dies without a word"
refused "dead batch search" "record: W/cache/launch-logs/k-first.log"
if [ "$(id -u)" != 0 ]; then
    fresh; taken j-first; chmod 000 "$logs/j-first.log"
    ask "unreadable log"; refused "unreadable" "j-first.log cannot be read"
    fresh; taken a-locked; taken b-match; chmod 000 "$logs/a-locked.log"
    ask "unreadable before a match"; refused "unreadable first" "a-locked.log cannot be read"
    fresh; taken a-match; taken b-locked; chmod 000 "$logs/b-locked.log"
    ask "match before an unreadable log"; refused "match first" "record: W/cache/launch-logs/a-match.log"
fi
echo "EVIDENCE-CLAIM holds"
