#!/usr/bin/env bash
# evidence: the last look of a check on a test machine finds a file the check's user left on a mounted filesystem other than the root and /run, and finds nothing on the same machine once it is gone
# verify: fix
# mutate: scripts/cr/pr-check-offbox-keeper.sh::no places+=
# not-shown: a whole check with its own user and suites; a number no user has stands in for that user, and the look is cut out of the program that runs the check
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
keeper="$PWD/scripts/cr/pr-check-offbox-keeper.sh" left="/dev/shm/ev-left.$$" uid=39999
unfit() { fail "$1"; }
sudo -n true || fail "no sudo on this machine"
trap 'sudo -n rm -f "$left"' EXIT

eval "$(sed -n '/^places=()/,/^for at in /p' "$keeper")"
eval "$(sed -n '/^no_file() {$/,/^}$/p' "$keeper")"
args="$(sed -n 's/^ *if no_file \(.*\); then return 0; else return 1; fi$/\1/p' "$keeper")"
[ -n "$args" ] || fail "the last look is not found in the program"
declare -a look; eval "look=($args)"
echo "the last look goes over: ${look[*]}"

{ : >"$left" && sudo -n chown "$uid" "$left"; } || fail "no file to leave behind"
if no_file "${look[@]}"; then fail "a file left in /dev/shm is not seen"; fi
echo "a file left in /dev/shm is seen"
sudo -n rm -f "$left"
start="$(date +%s%N)"
no_file / /run || fail "the look over / and /run does not call this machine clean"
mid="$(date +%s%N)"
no_file "${look[@]}" || fail "the last look does not call a clean machine clean"
end="$(date +%s%N)"
echo "clean machine: the look over / and /run took $(((mid - start) / 1000000)) ms, the last look $(((end - mid) / 1000000)) ms"
echo "EVIDENCE-CLAIM holds"
