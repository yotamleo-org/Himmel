#!/usr/bin/env bash
# t12-no-bloat-lib.sh: t12_verdict <add> <del> prints the T12 PASS/FAIL line (net growth <=1) and returns 0 or 1; sourced, sets no shell options.
# Platform guard: any POSIX bash 3.2+.
t12_verdict() {
    local add="$1" del="$2" net
    net=$((add - del))
    if [ "$net" -le 1 ]; then
        echo "PASS T12 no-bloat: root CLAUDE.md add=${add} del=${del} net=${net} (net growth <=1)."
        return 0
    fi
    echo "FAIL T12 no-bloat: root CLAUDE.md add=${add} del=${del} net=${net} -- a rule block was added." >&2
    return 1
}
