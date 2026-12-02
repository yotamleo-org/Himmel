#!/usr/bin/env bash
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
fixture="$(mktemp -d "${HIMMEL_TEST_TMPDIR:-${TMPDIR:-$HOME/himmel_tmp}}/context-defaults.XXXXXX")" || exit 1
trap 'rm -rf -- "$fixture"' EXIT
fail=0

check() {
    local name="$1" want="$2" root="$3" stale="${4:-}" en off
    local envargs=(-u HIMMEL_CONTEXT_DEFAULTS_ROOT HANDOVER_DIR="$root" HOME="$fixture/home")
    [ -z "$stale" ] || envargs=(HIMMEL_CONTEXT_DEFAULTS_ROOT="$stale" HANDOVER_DIR="$root" HOME="$fixture/home")
    # shellcheck disable=SC2016
    env "${envargs[@]}" bash -c '. "$1/context-defaults.sh"; context_defaults_enabled' _ "$here"
    en=$?
    # shellcheck disable=SC2016
    env "${envargs[@]}" bash -c '. "$1/context-defaults-switch.sh"; context_defaults_off' _ "$here"
    off=$?
    local want_en=1 want_off=0
    [ "$want" = on ] && { want_en=0; want_off=1; }
    if [ "$en" = "$want_en" ] && [ "$off" = "$want_off" ]; then
        printf 'ok   %s (%s): enabled=%s off=%s\n' "$name" "$want" "$en" "$off"
    else
        printf 'FAIL %s: want %s, enabled rc=%s (want %s), off rc=%s (want %s)\n' \
            "$name" "$want" "$en" "$want_en" "$off" "$want_off"
        fail=1
    fi
}

mkdir -p "$fixture/home" || exit 1
for c in none plain dangling tofile; do mkdir -p "$fixture/$c" || exit 1; done
: >"$fixture/plain/.context-defaults-off" || exit 1
ln -s "$fixture/nowhere" "$fixture/dangling/.context-defaults-off" || exit 1
: >"$fixture/target-file" || exit 1
ln -s "$fixture/target-file" "$fixture/tofile/.context-defaults-off" || exit 1

check "positive control, no marker: defaults on" on "$fixture/none"
check "plain marker file" off "$fixture/plain"
check "dangling symlink marker" off "$fixture/dangling"
check "symlink to a file marker" off "$fixture/tofile"
check "missing root, unresolved by handover_root" off "$fixture/missing"
check "stale override without a marker, marker in HANDOVER_DIR" off "$fixture/plain" "$fixture/none"
check "stale override with a marker, HANDOVER_DIR without one" on "$fixture/none" "$fixture/plain"

[ "$fail" = 0 ] && echo "PASS test-context-defaults" || echo "FAIL test-context-defaults"
exit "$fail"
