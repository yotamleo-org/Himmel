#!/usr/bin/env bash
# evidence: the last look of a check on a test machine goes over the writable filesystems the machine lists, leaves out a login user's runtime folder, and notices a disk lost during the run
# verify: fix
# mutate: scripts/cr/pr-check-offbox-keeper.sh::places+=
# not-shown: a real machine, a real left file and the time the look takes; a made-up mount table and stand-ins for sudo and find answer, and the look is cut out of the program that runs the check
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
keeper="$PWD/scripts/cr/pr-check-offbox-keeper.sh"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
printf 'none %s 0 0\n' "/ ext4 rw" "/srv/disk ext4 rw" "/srv/view proc rw" "/srv/image squashfs ro" "/run/user/1000/doc fuse.portal rw" >"$w/table"

unfit() { fail "$1"; }
sudo() { [ "$1" != -n ] || shift; "$@"; }
find() {
    local at
    case " $* " in *" -maxdepth 1 "*) [[ "$1" != /run/user/* ]]; return ;; esac
    for at in "$@"; do
        case "$at" in -*) break ;; esac
        [ "$at" != "$left" ] || echo "$at/left"
    done
}
export uid=39999
left=""
block="$(sed -n '/^places=()/,/^for at in /p' "$keeper")"
eval "${block//\/proc\/self\/mounts/\"\$w/table\"}"
eval "$(grep -E '^(first=|still\(\))' "$keeper")"
eval "$(sed -n '/^no_file() {$/,/^}$/p' "$keeper")"
args="$(sed -n 's/^ *if .*no_file \(.*\); then return 0; else return 1; fi$/\1/p' "$keeper")"
[ -n "$args" ] || fail "the last look is not found in the program"
declare -a look
eval "look=($args)"
echo "the last look goes over: ${look[*]}"

left=/srv/disk
if no_file "${look[@]}"; then fail "a file left on /srv/disk is not seen"; fi
echo "a file left on another disk is seen"
for left in /srv/view /srv/image /run/user/1000/doc ""; do
    no_file "${look[@]}" || fail "a clean machine is not called clean (${left:-nothing left})"
done
echo "a clean machine stays clean; a kernel view, a read-only mount and a runtime folder are not looked at"

declare -F still >/dev/null || fail "the places of the start are not checked"
still || fail "the places of the start are not found again"
grep -v ' /srv/disk ' "$w/table" >"$w/lost" || fail "cannot drop the disk from the table"
mv "$w/lost" "$w/table" || fail "cannot drop the disk from the table"
mounted || fail "cannot read the table without the disk"
if still; then fail "a disk lost during the run is not noticed"; fi
echo "a disk lost during the run is noticed"
echo "EVIDENCE-CLAIM holds"
