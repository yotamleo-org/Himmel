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
for var in $(git rev-parse --local-env-vars); do unset "$var"; done
git init -q "$work/repo" || exit 2
cd "$work/repo" || exit 2
git config core.hooksPath "$work/repo/.git/hooks" || exit 2

if command -v flock >/dev/null 2>&1; then
    for n in 1 2 3 4; do
        flock ".git/himmel-commit-slot.$n" sleep 60 &
        pids+=("$!")
    done
    for n in 1 2 3 4; do
        tries=0
        until flock -n ".git/himmel-commit-slot.$n" true; [ $? -eq 1 ]; do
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

    mkdir -p "$work/stub"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 71' >"$work/stub/flock"
    chmod +x "$work/stub/flock"
    PATH="$work/stub:$PATH" timeout 5 bash "$here/commit-slot.sh" 2>"$work/err71" || bad "a failing flock made the commit wait"
    grep -q 'lock call failed (71)' "$work/err71" || bad "a failing flock was not shown"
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

if command -v flock >/dev/null 2>&1; then
    mkdir -p scripts/hooks scripts/lib
    cp "$here/commit-slot.sh" scripts/hooks/
    cp "$here/../lib/git-clean.sh" scripts/lib/
    # shellcheck disable=SC2016
    printf '%s\n' 'flock -n ".git/himmel-commit-slot.$HIMMEL_COMMIT_SLOT" true; [ $? -ne 1 ] || printf "held %s" "$HIMMEL_COMMIT_SLOT"' 'sleep 60 >/dev/null 2>&1 &' 'echo $! >left.pid' >>.git/hooks/pre-commit
    out="$(timeout 20 .git/hooks/pre-commit 2>/dev/null)" || bad "the installed hook failed"
    kill -0 "$(cat left.pid)" 2>/dev/null || bad "the process left running is gone"
    slot="${out##* }"
    [ "$out" = "$(printf 'checks\nheld %s' "$slot")" ] || bad "the installed hook held no slot while its checks ran (got '$out')"
    flock -w 5 ".git/himmel-commit-slot.$slot" true || bad "a process a check left running kept the slot"
    pids+=("$(cat left.pid)")

    printf '%s\n' '#!/usr/bin/env -S bash -e' 'false' 'echo passed' >.git/hooks/pre-commit || exit 2
    bash "$here/install-commit-slots.sh" || bad "install into a hook with -e failed"
    out="$(timeout 20 .git/hooks/pre-commit 2>&1)"
    rc=$?
    if [ "$rc" -ne 1 ] || [[ "$out" == *passed* ]]; then
        bad "the slot lost the -e of the hook's first line (rc $rc, got '$out')"
    fi
fi

printf '%s\n' '#!/usr/bin/env python3' 'print()' >.git/hooks/pre-commit || exit 2
bash "$here/install-commit-slots.sh" 2>/dev/null && bad "a hook in another language was taken"
grep -q 'commit-slot' .git/hooks/pre-commit
[ $? -eq 1 ] || bad "a hook in another language was changed"

[ "$fail" -eq 0 ] && echo "PASS: commit-slot"
exit "$fail"
