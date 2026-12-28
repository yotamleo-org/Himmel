#!/usr/bin/env bash
# evidence: uninstall.sh decides whether a path lies in the real home without starting an extra process, and still refuses a removal there
# verify: fix
# mutate: scripts/uninstall.sh::while [ "${_p#//}" != "$_p" ]
# not-shown: whole uninstalls and their seconds, which the adopt sequence tests cover (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cli="$PWD/scripts/uninstall.sh"
[ -f "$cli" ] || fail "no uninstall.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13738.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$w"' EXIT
real="$(cd -P "$w" && pwd)" || fail "no scratch directory"
w="$real"
mkdir -p "$w/made-up/junk" "$w/real/folder" || fail "cannot build fixtures"
echo keep > "$w/real/folder/keep"
export HOME="$w/made-up"

cat > "$w/check.sh" <<'CHECK'
. "$1" --source-only || exit 9 # read-sink-ok: the driver passes this checkout's own uninstall.sh
notes="$2"
command_not_found_handle() { echo x >> "$notes"; return 127; }
PATH="$notes.none"
set -T
trap '[ "$BASH_SUBSHELL" -eq 0 ] || echo x >> "$notes"' DEBUG
real_home_under "$3" "$4"
rc=$?
trap - DEBUG
exit "$rc"
CHECK
cat > "$w/removal.sh" <<'REMOVAL'
. "$1" --source-only || exit 9 # read-sink-ok: the driver passes this checkout's own uninstall.sh
RH_ARMED=1
RH_HP="$2"
RH_ROOTS="$3"
guarded rm -rf -- "$4"
REMOVAL

: > "$w/notes"
bash "$w/check.sh" "$cli" "$w/notes" "//h/x/file" /h/x </dev/null; rc=$?
echo "1. //h/x/file under /h/x -> $rc (0 = inside)"
[ "$rc" = 0 ] || fail "a path in the home was not recognised"
bash "$w/check.sh" "$cli" "$w/notes" /h/xy /h/x </dev/null; rc=$?
echo "2. /h/xy under /h/x -> $rc (1 = outside)"
[ "$rc" = 1 ] || fail "a neighbour with the same beginning was not told apart"

bash "$w/removal.sh" "$cli" "$w/made-up" "$w/real" "$w/real/folder" </dev/null >"$w/out" 2>&1; rc=$?
kept=no; [ -f "$w/real/folder/keep" ] && kept=yes
echo "3. removal in the real home -> rc $rc, file kept: $kept"
[ "$rc" = 3 ] && [ "$kept" = yes ] || fail "the removal in the real home was not refused"
bash "$w/removal.sh" "$cli" "$w/made-up" "$w/real" "$w/made-up/junk" </dev/null >"$w/out" 2>&1; rc=$?
gone=yes; [ -e "$w/made-up/junk" ] && gone=no
echo "4. removal elsewhere -> rc $rc, gone: $gone"
[ "$rc" = 0 ] && [ "$gone" = yes ] || fail "a removal outside the real home did not happen"

n="$(grep -c x "$w/notes")"
echo "5. commands run in an extra process by the two checks -> $n"
[ "$n" = 0 ] || fail "the path check starts extra processes"

echo "EVIDENCE-CLAIM holds"
