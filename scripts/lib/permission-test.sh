#!/usr/bin/env bash
# permission-test.sh — effective directory-write control for shell suites
# Source after creating the fixture and removing write bits.
# Platform guard: POSIX shell-test helper.
test_dir_unwritable() {
    local probe
    if probe="$(mktemp "$1/.write-probe.XXXXXX" 2>/dev/null)"; then
        rm -f "$probe"
        printf 'SKIP - %s: chmod did not deny directory writes (root or filesystem permissions)\n' "$2"
        return 1
    fi
    return 0
}
