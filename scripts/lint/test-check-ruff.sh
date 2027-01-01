#!/usr/bin/env bash
# Promise: a Python finding above the starting list is red, and a line of the list that nothing needs any more is named.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 1
tmp=$(tmpdir) || exit 1
trap 'rm -rf "$tmp"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
fail=0

repo=$tmp/repo
mkdir -p "$repo/scripts/lint"
git -C "$repo" init -q || exit 1
repo=$(cd "$repo" && pwd -P)
stub=$tmp/ruff
unset STUB_RC
mkdir "$repo/build" && : > "$repo/a.py" && : > "$repo/build/kept.py" || exit 1
git -C "$repo" add -f a.py build/kept.py || exit 1
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"\ncat "%s/findings.json"\nexit "%s"\n' "$tmp" "$tmp" "\${STUB_RC:-0}" > "$stub"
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
    out=$(cd "$repo" && RUFF_BIN="$stub" bash "$here/check-ruff.sh" "${@:4}" 2>&1)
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
run "a line asking for too many is a warning that names the refresh" 0 "WARN stale a.py F401: 1 found, 2 listed: refresh with: bash scripts/lint/check-ruff.sh --write-baseline"
findings > "$tmp/findings.json"
run "a line with no finding is a warning that names the refresh" 0 "WARN stale a.py F401: none found: refresh with: bash scripts/lint/check-ruff.sh --write-baseline"
findings b.py:B006 > "$tmp/findings.json"
run "a new finding beside a stale line is red" 1 "NEW  b.py B006"
STUB_RC=2 run "a ruff that fails is not a pass" 2 "did not run"
mkdir -p "$repo/.github/ci-image" && printf 'ruff==1.2.3 \\\n    --hash=sha256:0\n' > "$repo/.github/ci-image/requirements-ruff.txt" || exit 1
stub=$tmp/absent run "a missing ruff names the command that installs the pinned one" 2 "uv tool install ruff==1.2.3 (the pin is in .github/ci-image/requirements-ruff.txt)"

commit() { git -C "$repo" -c user.name=t -c user.email=t@invalid commit -q --no-verify -m "$1"; }
commit base || exit 1
run "a commit that cannot be read is not a pass" 2 "cannot read" --base nothing
run "a missing commit is not a pass" 2 "needs a commit" --base

findings b.py:B006 a.py:F401 b.py:B006 > "$tmp/findings.json"
(cd "$repo" && RUFF_BIN="$stub" bash "$here/check-ruff.sh" --write-baseline) || fail=1
run "a written baseline passes" 0 "nothing above"

if grep -qx 'build/kept.py' "$tmp/args"; then
    echo "ok   a tracked file in a folder ruff skips by itself is named to it"
else
    echo "FAIL a tracked file in a folder ruff skips by itself is named to it"
    fail=1
fi

: > "$repo/scripts/lint/ruff-baseline.tsv"
findings a.py:F401 > "$tmp/findings.json"
run "an empty baseline still names a finding" 1 "NEW  a.py F401"
baseline a.py F401 1x
run "a count that is no number is red" 2 "BAD"
printf 'a.py\tF401\t1\na.py\tF401\t9\n' > "$repo/scripts/lint/ruff-baseline.tsv"
run "a line listed twice is red" 2 "BAD"

baseline a.py F401 2
cp "$repo/scripts/lint/ruff-baseline.tsv" "$tmp/kept.tsv"
unwritten() {
    if [ "$rc" -ne 0 ] && cmp -s "$repo/scripts/lint/ruff-baseline.tsv" "$tmp/kept.tsv"; then
        echo "ok   $1"
    else
        echo "FAIL $1: rc=$rc"
        fail=1
    fi
}
(cd "$repo" && trap '' XFSZ && ulimit -f 0 && RUFF_BIN="$stub" bash "$here/check-ruff.sh" --write-baseline >/dev/null 2>&1)
rc=$?
unwritten "a baseline that cannot be written stays as it was"
findings > "$tmp/findings.json"
(cd "$repo" && RUFF_BIN="$stub" bash "$here/check-ruff.sh" --write-baseline >/dev/null 2>&1)
rc=$?
unwritten "a refresh that found nothing does not empty the baseline"
findings a.py:F401 > "$tmp/findings.json"
mkdir "$tmp/bin" || exit 1
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/sort"
chmod +x "$tmp/bin/sort"
(cd "$repo" && PATH="$tmp/bin:$PATH" RUFF_BIN="$stub" bash "$here/check-ruff.sh" --write-baseline >/dev/null 2>&1)
rc=$?
unwritten "findings that cannot be counted write no baseline"

printf 'import os\nprint(1)\n' > "$repo/a.py"
git -C "$repo" add -f a.py scripts/lint/ruff-baseline.tsv && commit listed || exit 1
findings a.py:F401 a.py:F401 a.py:F401 > "$tmp/findings.json"
run "a new finding is red on a change" 1 "NEW  a.py F401: 3 found, 2 listed" --base HEAD
baseline a.py F401 3
run "a change that adds to the list is red" 1 "GROWN a.py F401: 3 listed, 2 before" --base HEAD
findings a.py:F401 b.py:F401 > "$tmp/findings.json"
baseline a.py F401 1 b.py F401 1
run "room that one file gave up is not for another file" 1 "GROWN b.py F401: 1 listed, 0 before" --base HEAD
findings c.py:F401 c.py:F401 > "$tmp/findings.json"
baseline c.py F401 2
git -C "$repo" mv a.py c.py && git -C "$repo" add scripts/lint/ruff-baseline.tsv && commit moved || exit 1
run "a line may move with its file" 0 "nothing above" --base HEAD^
git -C "$repo" rm -q c.py && commit gone || exit 1
findings > "$tmp/findings.json"
run "the line of a deleted file is named" 0 "WARN stale c.py F401: none found" --base HEAD^

exit "$fail"
