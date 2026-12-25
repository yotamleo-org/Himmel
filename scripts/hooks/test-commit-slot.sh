#!/usr/bin/env bash
# Tests for commit-slot.sh and install-commit-slots.sh.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$here/../lib/prim.sh"

fail=0
bad() { echo "FAIL: $1"; fail=1; }

work="$(tmpdir)" || exit 2
pids=()
# shellcheck disable=SC2329
cleanup() {
    [ "${#pids[@]}" -eq 0 ] || kill "${pids[@]}" 2>/dev/null
    rm -rf "$work"
}
trap cleanup EXIT

unset HIMMEL_COMMIT_SLOT
git init -q "$work/repo" || exit 2
cd "$work/repo" || exit 2

if command -v flock >/dev/null 2>&1; then
    for n in 1 2 3 4; do
        flock ".git/himmel-commit-slot.$n" sleep 60 &
        pids+=("$!")
    done
    for n in 1 2 3 4; do
        tries=0
        while flock -n ".git/himmel-commit-slot.$n" true; do
            sleep 0.1
            tries=$((tries + 1))
            [ "$tries" -lt 50 ] || { bad "holder $n never locked"; break; }
        done
    done

    out="$(HIMMEL_COMMIT_SLOT=2 timeout 5 bash "$here/commit-slot.sh" 2>&1)" || bad "a commit inside a commit waited"
    [ -z "$out" ] || bad "a commit inside a commit printed: $out"

    timeout 6 bash "$here/commit-slot.sh" 2>"$work/err"
    rc=$?
    [ "$rc" -eq 124 ] || bad "fifth commit did not wait (rc $rc)"
    grep -q 'four commits are running' "$work/err" || bad "the wait was not shown"

    pkill -P "${pids[0]}" 2>/dev/null
    kill -9 "${pids[0]}" 2>/dev/null
    printf '%s\n' ". \"\$1\"" "printf %s \"\$HIMMEL_COMMIT_SLOT\"" >"$work/take.sh"
    out="$(timeout 10 bash "$work/take.sh" "$here/commit-slot.sh" 2>/dev/null)"
    [ "$out" = 1 ] || bad "a dead holder did not free its slot (got '$out')"
    for p in "${pids[@]}"; do pkill -P "$p" 2>/dev/null; done
else
    echo "SKIP: flock is missing"
fi

mkdir -p .git/hooks
printf '%s\n' '#!/usr/bin/env bash' 'echo checks' >.git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
bash "$here/install-commit-slots.sh" || bad "install failed"
bash "$here/install-commit-slots.sh" || bad "second install failed"
[ "$(grep -c 'commit-slot\.sh' .git/hooks/pre-commit)" -eq 1 ] || bad "install is not idempotent"
[ -x .git/hooks/pre-commit ] || bad "hook lost its execute bit"
[ "$(.git/hooks/pre-commit 2>&1)" = checks ] || bad "hook without the slot script does not run the checks"

[ "$fail" -eq 0 ] && echo "PASS: commit-slot"
exit "$fail"
