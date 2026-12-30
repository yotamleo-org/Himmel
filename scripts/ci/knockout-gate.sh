#!/usr/bin/env bash
# Revert the non-test half of a PR in a disposable worktree. At least one
# impacted suite must fail there; unchanged-green or untested changes fail.
# Usage: knockout-gate.sh <base>..<head>
#        knockout-gate.sh <base> <head>
# Exit: 0 detected, 1 failed gate, 2 usage, 3 not applicable, 4 no verdict.
# Env: SUITE_TIMEOUT per-suite cap in seconds (default 600).
#      SUITE_TIMEOUTS space-separated <suite path>=<seconds> overrides of it.
# Platform: bash 3.2+, git, timeout; suite runtimes must already be installed.
# JS suite deps are installed per scratch tree by the selector's --run
# (lockfile-pinned, --ignore-scripts), never fetched by a bare npx or bun.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
TOOLS="$(cd "$(dirname "$0")/../cr" && pwd)" || exit 1
usage() { echo 'usage: knockout-gate.sh <base>..<head> | <base> <head>' >&2; exit 2; }
verdict_file="${KNOCKOUT_VERDICT_FILE:-}"
unset KNOCKOUT_VERDICT_FILE
record() {
    [ -z "$verdict_file" ] || printf '%s\n' "$1" >> "$verdict_file"
}
verdict() {
    record "verdict=$1"
    printf 'knockout-gate: verdict %s\n' "$1"
}
fail() { printf 'knockout-gate: %s\n' "$*" >&2; verdict none >&2; exit 1; }
case $# in
    1)
        case "$1" in *...*|..*|*..) usage ;; *..*) ;; *) usage ;; esac
        base_arg="${1%%..*}"; head_arg="${1#*..}" ;;
    2) base_arg="$1"; head_arg="$2" ;;
    *) usage ;;
esac
base=$(git rev-parse --verify --quiet --end-of-options "${base_arg}^{commit}") || usage
head=$(git rev-parse --verify --quiet --end-of-options "${head_arg}^{commit}") || usage
root=$(git rev-parse --show-toplevel) || fail not-a-worktree
cd "$root" || fail worktree-unreadable
base=$(git merge-base "$base" "$head") || fail no-merge-base
# shellcheck source=../lib/prim.sh
. "$TOOLS/../lib/prim.sh" || fail prim-lib-missing
work=$(tmpdir) || fail scratch-create
work=$(cd "$work" && pwd) || fail scratch-unreadable
tree="$work/tree"
suite_pid=''
end_suite() {
    [ -z "$suite_pid" ] || kill -KILL -- "-$suite_pid" 2>/dev/null || true
    suite_pid=''
}
cleanup() {
    local rc=$?
    trap - EXIT HUP INT TERM
    end_suite
    if [ -e "$tree/.git" ]; then
        git -C "$root" worktree remove --force "$tree" || rc=1
    fi
    rm -rf -- "$work" || rc=1
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test_path_p() {
    case "$1" in
        */tests/*|tests/*|*/test/*|test/*|*/__tests__/*|__tests__/*) return 0 ;;
    esac
    case "${1##*/}" in
        test-*.sh|*.test.[a-z]*) return 0 ;;
    esac
    return 1
}
git diff -z --name-only --no-renames "$base" "$head" > "$work/changed" || fail diff
: > "$work/non-test" || fail scratch-write
has_test=no
while IFS= read -r -d '' path; do
    case "$path" in *$'\n'*) fail newline-path ;; esac
    printf 'knockout-gate: changed %s\n' "$path"
    if test_path_p "$path"; then
        has_test=yes
    else
        printf '%s\0' "$path" >> "$work/non-test" || fail scratch-write
    fi
done < "$work/changed"
record "tests=$has_test"
if [ ! -s "$work/non-test" ]; then
    echo 'knockout-gate: not-applicable (test-only diff)'
    verdict not-applicable
    exit 3
fi

bash "$TOOLS/impacted-suites.sh" "$base..$head" > "$work/suites" || fail selector
[ -s "$work/suites" ] || fail no-suites
cmds=()
skip=()
skipped=0
set_aside() {
    skip[n]=no-count
    skipped=$((skipped + 1))
    printf 'knockout-gate: not-judged %s\n' "$1"
}
n=0
while IFS= read -r suite; do
    [ -n "$suite" ] || continue
    n=$((n + 1))
    case "${suite##*/}" in
        test-*.sh) cmds[n]=$(printf 'bash %q' "$suite") ;;
        *)
            bash "$TOOLS/impacted-suites.sh" --runner "$suite" > /dev/null || { set_aside "runner-unmapped $suite"; skip[n]=no-run; }
            cmds[n]=$(printf 'bash %q --run %q' "$TOOLS/impacted-suites.sh" "$suite") ;;
    esac
done < "$work/suites"
[ "$n" -gt 0 ] || fail no-suites
suite_timeout="${SUITE_TIMEOUT:-600}"
case "$suite_timeout" in ''|*[!0-9]*) fail "bad SUITE_TIMEOUT '$suite_timeout'" ;; esac
[ "$((10#$suite_timeout))" -ge 1 ] || fail "bad SUITE_TIMEOUT '$suite_timeout'"
command -v timeout >/dev/null 2>&1 || fail 'runner-unavailable timeout'
for entry in ${SUITE_TIMEOUTS:-}; do
    case "$entry" in ?*=*) ;; *) fail "bad SUITE_TIMEOUTS '$entry'" ;; esac
    case "${entry#*=}" in ''|*[!0-9]*) fail "bad SUITE_TIMEOUTS '$entry'" ;; esac
    [ "$((10#${entry#*=}))" -ge 1 ] || fail "bad SUITE_TIMEOUTS '$entry'"
done
cap_for() {
    local entry
    for entry in ${SUITE_TIMEOUTS:-}; do
        [ "${entry%%=*}" = "$1" ] && { echo "$((10#${entry#*=}))"; return; }
    done
    echo "$suite_timeout"
}
output_cap=1048576
print_capped() {
    local file="$1" size="$2" half=$((output_cap / 2))
    [ "$size" -gt 0 ] || return 0
    if [ "$size" -le "$output_cap" ]; then head -c "$size" "$file"; return; fi
    head -c "$half" "$file"
    printf '\nknockout-gate: output cut: %s of %s was %s bytes, %s from its middle are not printed (the exit code stands)\n' \
        "${file##*/}" "$3" "$size" "$((size - output_cap))"
    tail -c "+$((size - half + 1))" "$file" | head -c "$half"
}
run_suites() {
    local phase="$1" suite command rc cap out_size err_size
    n=0
    while IFS= read -r suite; do
        [ -n "$suite" ] || continue
        n=$((n + 1))
        [ "${skip[$n]:-}" != no-run ] || continue
        command="${cmds[$n]}"
        rc=0
        cap=$(cap_for "$suite")
        rm -f -- "$work/stdout" "$work/stderr" || fail scratch-write
        set -m
        (cd "$tree" && exec timeout -k 5 "$cap" bash -c "$command" < /dev/null) >> "$work/stdout" 2>> "$work/stderr" &
        suite_pid=$!
        set +m
        wait "$suite_pid" || rc=$?
        end_suite
        out_size=$(($(wc -c < "$work/stdout")))
        err_size=$(($(wc -c < "$work/stderr")))
        print_capped "$work/stdout" "$out_size" "$suite"
        print_capped "$work/stderr" "$err_size" "$suite" >&2
        [ -z "${skip[$n]:-}" ] || continue
        if [ "$err_size" -gt 0 ] && grep -q 'impacted-suites: FAIL_INSTALL' < <(head -c "$err_size" "$work/stderr"); then
            [ "$phase" = baseline ] || fail "deps-install-failed $suite"
            set_aside "deps-install-failed $suite"
            continue
        fi
        printf 'knockout-gate: %s suite %s exit=%s\n' "$phase" "$suite" "$rc"
        case "$phase:$rc" in knockout:125|knockout:126|knockout:127) fail "runner-unavailable $suite (exit=$rc)" ;; esac
        if [ "$phase" = baseline ] && [ "$rc" -ne 0 ]; then
            set_aside "baseline-red $suite (exit=$rc, 124/137 = timed out after ${cap}s; not knockout evidence)"
            continue
        fi
        [ "$rc" -eq 0 ] || red=$((red + 1))
    done < "$work/suites"
}
git worktree add --detach "$tree" "$head" || fail worktree-add
red=0
run_suites baseline
git worktree remove --force "$tree" || fail baseline-cleanup
git worktree add --detach "$tree" "$head" || fail worktree-add
git -C "$tree" --literal-pathspecs restore --source="$base" --staged --worktree \
    --pathspec-from-file="$work/non-test" --pathspec-file-nul || fail restore
run_suites knockout
if [ "$red" -gt 0 ]; then
    printf 'knockout-gate: detected (%s of %s suites failed, %s set aside)\n' "$red" "$((n - skipped))" "$skipped"
    verdict can-fail
elif [ "$skipped" -gt 0 ]; then
    printf 'knockout-gate: no-verdict (%s of %s suites set aside, none of the rest failed)\n' "$skipped" "$n" >&2
    verdict none
    exit 4
else
    printf 'knockout-gate: all-green (%s suites; non-test change not detected)\n' "$n" >&2
    verdict cannot-fail
    exit 1
fi
