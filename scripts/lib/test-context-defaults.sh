#!/usr/bin/env bash
# The two readers of the shared .context-defaults-off switch must agree:
# context_defaults_off is the exact negation of context_defaults_enabled.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
fixture="$(mktemp -d "${HIMMEL_TEST_TMPDIR:-${TMPDIR:-$HOME/himmel_tmp}}/context-defaults.XXXXXX")" || exit 1
trap 'rm -rf -- "$fixture"' EXIT
fail=0

check() {
    local name="$1" root="$2" want="$3" en off
    # shellcheck disable=SC2016
    if [ "$root" = - ]; then
        env -u HIMMEL_CONTEXT_DEFAULTS_ROOT HANDOVER_DIR="$fixture/unresolved" HOME="$fixture/home" \
            bash -c '. "$1/context-defaults.sh"; context_defaults_enabled' _ "$here"
        en=$?
        env -u HIMMEL_CONTEXT_DEFAULTS_ROOT HANDOVER_DIR="$fixture/unresolved" HOME="$fixture/home" \
            bash -c '. "$1/context-defaults-switch.sh"; context_defaults_off' _ "$here"
        off=$?
    else
        env HANDOVER_DIR="$root" HIMMEL_CONTEXT_DEFAULTS_ROOT="$root" HOME="$fixture/home" \
            bash -c '. "$1/context-defaults.sh"; context_defaults_enabled' _ "$here"
        en=$?
        env HANDOVER_DIR="$root" HIMMEL_CONTEXT_DEFAULTS_ROOT="$root" HOME="$fixture/home" \
            bash -c '. "$1/context-defaults-switch.sh"; context_defaults_off' _ "$here"
        off=$?
    fi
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

check "positive control, no marker: defaults on" "$fixture/none" on
check "plain marker file" "$fixture/plain" off
check "dangling symlink marker" "$fixture/dangling" off
check "symlink to a file marker" "$fixture/tofile" off
check "missing root" "$fixture/missing" off
check "unresolved root" - off

[ "$fail" = 0 ] && echo "PASS test-context-defaults" || echo "FAIL test-context-defaults"
exit "$fail"
