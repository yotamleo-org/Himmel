#!/usr/bin/env bash
# scripts/upstream/run-target-tests.sh — run an upstream target's tests under a
# throwaway HERMES_HOME.
#
set -uo pipefail

usage() {
    echo "usage: run-target-tests.sh [--cwd <dir>] [--] <test-cmd> [args...]" >&2
    exit 2
}

cwd=""
while [ $# -gt 0 ]; do
    case "$1" in
        --cwd) [ $# -ge 2 ] || usage; cwd=$2; shift 2 ;;
        --) shift; break ;;
        -h|--help) usage ;;
        *) break ;;
    esac
done
[ $# -gt 0 ] || usage

live_env=${HERMES_HOME:-}
live_default=${HOME:-}/.hermes

sandbox=""
# shellcheck disable=SC2329,SC2317  # invoked via traps
cleanup() {
    case "$sandbox" in
        */hermes-test-home.*) [ -d "$sandbox" ] && rm -rf "$sandbox" ;;
    esac
    return 0
}
trap cleanup EXIT
child=""
# shellcheck disable=SC2329,SC2317  # invoked via traps
on_signal() {
    if [ -n "$child" ]; then
        kill -TERM "$child" 2>/dev/null
        wait "$child" 2>/dev/null
    fi
    cleanup
    exit "$1"
}
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

if [ -n "$cwd" ]; then
    cd "$cwd" || { echo "run-target-tests: cannot cd to '$cwd'" >&2; exit 2; }
fi

# prim-ok: cleanup() removes only a */hermes-test-home.* path, so the name is a safety check
sandbox=$(mktemp -d "${TMPDIR:-/tmp}/hermes-test-home.XXXXXX") \
    || { echo "run-target-tests: cannot create a temporary HERMES_HOME" >&2; exit 2; }

phys() { (cd "$1" 2>/dev/null && pwd -P); }
sb=$(phys "$sandbox") || sb=$sandbox

for live in "$live_env" "$live_default"; do
    [ -n "$live" ] || continue
    lp=$(phys "$live") || lp=${live%/}
    [ -n "$lp" ] || continue
    case "$sb/" in
        "$lp"/*)
            echo "run-target-tests: REFUSING — sandbox HERMES_HOME '$sb' would equal or sit inside the live hermes home '$lp'; the target would write live state. Fix TMPDIR/HERMES_HOME and re-run." >&2
            exit 2
            ;;
    esac
done

unset_args=()
while IFS= read -r name; do
    [ -n "$name" ] && unset_args+=(-u "$name")
done < <(env | sed -n 's/^\(HERMES_[A-Za-z0-9_]*\)=.*/\1/p')

echo "run-target-tests: HERMES_HOME=$sandbox (live home not inherited; $(( ${#unset_args[@]} / 2 )) inherited HERMES_* vars scrubbed)" >&2

env ${unset_args[@]+"${unset_args[@]}"} HERMES_HOME="$sandbox" "$@" <&0 &
child=$!
wait "$child"
rc=$?
child=""
exit "$rc"
