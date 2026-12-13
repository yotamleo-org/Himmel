#!/usr/bin/env bash
# Promise: on a host with no flock on PATH, a lock taken through flock.sh still excludes a second holder.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/himmel-tmp.sh" || exit 2
T="$(himmel_tmp_mkdir test-flock)" || exit 2
HOLDER=""
trap '[ -z "$HOLDER" ] || kill "$HOLDER" 2>/dev/null; rm -rf "$T"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf 'FAIL - %s (want %s, got %s)\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}

mkdir "$T/bin"
for tool in bash perl jq git python3 cat mkdir date sleep dirname basename mktemp rm mv cp ln sed grep awk head tail tr wc cut sort uname id stat env chmod ls readlink; do
    path="$(type -P "$tool")" && ln -s "$path" "$T/bin/$tool"
done
check 'the test PATH hides flock' '' "$(PATH="$T/bin" type -P flock)"

cat > "$T/take.sh" <<EOF
. "$HERE/flock.sh" || exit 99
exec 9>>"$T/lock" || exit 98
himmel_flock "\$@" 9
EOF
take() { PATH="$T/bin" bash "$T/take.sh" "$@" 2>/dev/null; echo "$?"; }
hold() {
    rm -f "$T/held"
    PATH="$T/bin" bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -x 9 || exit 97; : > "$3"; exec sleep 30' _ "$HERE/flock.sh" "$T/lock" "$T/held" 2>/dev/null &
    HOLDER=$!
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -e "$T/held" ] && return 0; sleep 0.1; done
    return 1
}
drop() { kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; HOLDER=""; }

check 'a free lock is taken without blocking' 0 "$(take -n)"
hold; check 'a holder takes the lock' 0 "$?"
check '-n is refused while another process holds it' 1 "$(take -n)"
check '-E sets the refusal code' 75 "$(take -n -E 75)"
check '-w gives up while the lock stays held' 1 "$(take -x -w 0.3)"
check 'the command form is refused too' 1 "$(PATH="$T/bin" bash -c '. "$1" && himmel_flock -n "$2" true' _ "$HERE/flock.sh" "$T/lock" 2>/dev/null; echo $?)"
drop
check 'a killed holder releases the lock' 0 "$(take -n)"
check 'a lock call succeeds and prints nothing' 0 "$(PATH="$T/bin" bash -c '. "$1" && himmel_flock -n "$2" bash -c :' _ "$HERE/flock.sh" "$T/quiet.lock" 2>&1; echo $?)"
check 'the command form returns the command status' 7 "$(PATH="$T/bin" bash -c '. "$1" && himmel_flock -n "$2" bash -c "exit 7"' _ "$HERE/flock.sh" "$T/lock" 2>/dev/null; echo $?)"

if [ -n "$(type -P flock)" ]; then
    hold
    check 'util-linux flock is refused by a fallback holder' 1 "$(flock -n "$T/lock" true; echo $?)"
    drop
fi

mkdir "$T/fleet"
printf '{"schema":1,"workers":[]}\n' > "$T/fleet/chief.fleet.json"
m="$T/fleet/chief.fleet.json"
rm -f "$T/held"
PATH="$T/bin" bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -x 9 || exit 97; : > "$3"; sleep 2; : > "$4"' _ "$HERE/flock.sh" "$m.lock" "$T/held" "$T/releasing" 2>/dev/null &
HOLDER=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -e "$T/held" ] && break; sleep 0.1; done
PATH="$T/bin" bash "$ROOT/scripts/handover/chief-kit/fleet-manifest.sh" watch "$m" add 5 --repo acme/demo >"$T/out" 2>&1
check 'fleet-manifest.sh writes its row with no flock on PATH' 0 "$?"
check 'the manifest holds exactly the requested PR 5 row' '[{"pr":5,"repo":"acme/demo"}]' "$(jq -c '[.watch[]? | {pr,repo}]' "$m")"
[ -e "$T/releasing" ]; check 'fleet-manifest.sh waited for the lock holder' 0 "$?"
drop

[ "$fails" -eq 0 ] || { cat "$T/out"; printf '%s failure(s)\n' "$fails"; exit 1; }
echo 'all flock rows passed'
