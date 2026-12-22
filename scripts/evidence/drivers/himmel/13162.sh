#!/usr/bin/env bash
# evidence: the fetch-health test suite passes on a station that holds a key in its environment and its macOS Keychain, never prints it and never runs the station's Keychain tool.
# verify: fix
# mutate: scripts/luna/test_fetch_health.py::os.environ.clear()
set -uo pipefail
# not-shown: a real macOS Keychain (https://ss64.com/mac/security.html), which a stub tool and a stub uname stand in for, and the Linux password store, which the suite's own tests cover

cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
fx="planted-station-value-$$"
bad=0

station() {
    local name="$1" out="$w/$1/out" chains="$w/$1/station/Library/Keychains" rc leaks calls
    mkdir -p "$w/$name/bin" "$chains" || exit 2
    : >"$chains/login.keychain-db"
    : >"$w/$name/calls"
    printf '#!/bin/sh\necho call >>"%s"\necho "%s"\n' "$w/$name/calls" "$fx" >"$w/$name/bin/security"
    [ "$name" = native ] || printf '#!/bin/sh\necho Darwin\n' >"$w/$name/bin/uname"
    chmod +x "$w/$name/bin/"* || exit 2
    env HOME="$w/$name/station" PATH="$w/$name/bin:$PATH" FIRECRAWL_API_KEY="$fx" \
        python3 -B scripts/luna/test_fetch_health.py >"$out" 2>&1
    rc=$?
    leaks=$(grep -c -- "$fx" "$out")
    calls=$(grep -c . "$w/$name/calls")
    printf '%s station: suite rc=%s, output lines showing the planted value=%s, station Keychain tool runs=%s\n' \
        "$name" "$rc" "$leaks" "$calls"
    sed -n 's/^\(Ran [0-9]* tests\).*/  \1/p; s/^\(FAILED\|OK\).*/  &/p' "$out"
    if [ "$rc" != 0 ] || [ "$leaks" != 0 ] || [ "$calls" != 0 ]; then bad=1; fi
}

station native
station macos
if [ "$bad" = 0 ]; then
    echo 'EVIDENCE-CLAIM holds'
else
    echo 'EVIDENCE-CLAIM fails: the suite read, printed or failed on a station key'
    exit 1
fi
