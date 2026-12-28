#!/usr/bin/env bash
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/check-ruff.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
fail=0

repo=$tmp/repo
mkdir -p "$repo/scripts/lint"
git -C "$repo" init -q || exit 1
repo=$(cd "$repo" && pwd -P)
stub=$tmp/ruff
printf '#!/bin/sh\ncat "%s/findings.json"\nexit "%s"\n' "$tmp" "\${STUB_RC:-0}" > "$stub"
chmod +x "$stub"

findings() {
    local sep="" f
    printf '['
    for f in "$@"; do
        printf '%s{"filename":"%s/%s","code":"%s"}' "$sep" "$repo" "${f%:*}" "${f#*:}"
        sep=,
    done
    printf ']'
}
baseline() { printf '%s\t%s\t%s\n' "$@" > "$repo/scripts/lint/ruff-baseline.tsv"; }
run() {
    local out rc
    out=$(cd "$repo" && RUFF_BIN="$stub" bash "$here/check-ruff.sh" 2>&1)
    rc=$?
    if [ "$rc" -eq "$2" ] && [[ "$out" == *"$3"* ]]; then
        echo "ok   $1"
    else
        echo "FAIL $1: rc=$rc, output: $out"
        fail=1
    fi
}

baseline a.py F401 2
findings a.py:F401 a.py:F401 > "$tmp/findings.json"
run "findings equal to the baseline pass" 0 "nothing above"
findings a.py:F401 a.py:F401 a.py:F401 > "$tmp/findings.json"
run "one more of a listed rule is red" 1 "NEW  a.py F401: 3 found, 2 listed"
findings a.py:F401 a.py:F401 b.py:B006 > "$tmp/findings.json"
run "a finding in an unlisted file is red" 1 "NEW  b.py B006"
findings a.py:F401 > "$tmp/findings.json"
run "a line asking for too many is red" 1 "STALE a.py F401: 1 found"
findings > "$tmp/findings.json"
run "a line with no finding is red" 1 "STALE a.py F401: none found"
STUB_RC=2 run "a ruff that fails is not a pass" 2 "did not run"

findings b.py:B006 a.py:F401 b.py:B006 > "$tmp/findings.json"
(cd "$repo" && RUFF_BIN="$stub" bash "$here/check-ruff.sh" --write-baseline) || fail=1
run "a written baseline passes" 0 "nothing above"

exit "$fail"
