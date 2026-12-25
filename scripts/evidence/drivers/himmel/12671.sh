#!/usr/bin/env bash
# evidence: with no flock program on PATH, the exact-head GO lock line of auto-go.sh still takes its lock, refuses a second contender while it is held, and frees it when the holder exits.
# not-shown: a real macOS host, and the whole GO act past the lock
# mutate: scripts/handover/chief-kit/auto-go.sh::himmel_flock 8 ||
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
ago="$PWD/scripts/handover/chief-kit/auto-go.sh"
lib="$PWD/scripts/lib/flock.sh"
[ -f "$ago" ] && [ -f "$lib" ] || fail 'auto-go.sh or flock.sh absent'

w="$(mktemp -d "${TMPDIR:?}/ev-ago.XXXXXX")" || fail 'no scratch directory' # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT

mkdir "$w/bin" || fail 'no scratch directory'
for f in /usr/bin/* /bin/*; do
    case "${f##*/}" in flock) continue ;; esac
    [ -L "$w/bin/${f##*/}" ] || ln -s "$f" "$w/bin/${f##*/}" || fail 'cannot link the tool directory' # prim-ok: hides the lock tool from PATH, takes no lock
done
export PATH="$w/bin"
[ -z "$(type -P flock)" ] || fail 'flock is still on PATH' # prim-ok: asserts the lock tool is hidden, takes no lock
echo "1. PATH holds no flock program (stock macOS)"

line="$(grep -E '^(himmel_)?flock 8 \|\| fail 9 ' "$ago")" # prim-ok: reads the lock line, takes no lock
[ -n "$line" ] || fail 'the exact-head GO lock line is gone'
echo "2. lock line: ${line%%;*}"

code="${line%%  #*}"
tail=" 8 || fail 9 'cannot take exact-head GO lock'"
[ "$code" = "himmel_flock$tail" ] || [ "$code" = "flock$tail" ] || fail 'the exact-head GO lock line is not the expected one' # prim-ok: compares the lock line, takes no lock
want="{ [ -n \"\${HIMMEL_FLOCK_BIN:-}\" ] && declare -F himmel_flock >/dev/null 2>&1; } || fail 9 'cannot take exact-head GO lock'" # prim-ok: the expected backend guard line, takes no lock
guard="$(grep -xF "$want" "$ago")" # prim-ok: reads the backend guard line, takes no lock
[ -n "$guard" ] || [ "$code" = "flock$tail" ] || fail 'the backend guard line is gone' # prim-ok: compares the lock line, takes no lock

{
    cat <<'EOS'
. "$HERE_ARG/../../lib/flock.sh" || exit 99
fail() { echo "auto-go: $2" >&2; exit "$1"; }
exec 8>>"$1" || exit 98
EOS
    printf '%s\n' "$guard" "$code"
    cat <<'EOS'
: > "$2"
[ -z "${3:-}" ] || exec sleep 30
EOS
} > "$w/take.sh"
export HERE_ARG="$PWD/scripts/handover/chief-kit"
lockfile="$w/go.lock"
wait_for() {
    local i
    for ((i = 0; i < 100; i++)); do [ -e "$1" ] && return 0; sleep 0.1; done
    return 1
}

(cd "$w" && exec bash take.sh "$lockfile" "$w/free") 2>&1; rc=$?
echo "3. take the GO lock, no other holder -> exit $rc"
[ "$rc" -eq 0 ] && [ -e "$w/free" ] || fail 'the GO lock could not be taken'

bash "$w/take.sh" "$lockfile" "$w/held" hold &
holder=$!
wait_for "$w/held" || fail 'the first contender never got the lock'
bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -n 9' _ "$lib" "$lockfile"; rc=$?
echo "4. second contender, -n while the first holds -> exit $rc"
[ "$rc" -eq 1 ] || fail 'the lock was not refused'

kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null; holder=""
bash -c '. "$1" || exit 99; exec 9>>"$2" || exit 98; himmel_flock -n 9' _ "$lib" "$lockfile"; rc=$?
echo "5. holder killed, new contender -> exit $rc"
[ "$rc" -eq 0 ] || fail 'the killed holder kept the lock'

echo "EVIDENCE-CLAIM holds"
