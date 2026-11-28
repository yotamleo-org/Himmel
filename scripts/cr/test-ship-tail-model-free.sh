#!/usr/bin/env bash
# Regression guard: the deterministic ship tail
# (merge-on-green.sh, ready-check.sh, tick.sh, check-ci.sh) must never gain a
# headless `claude -p`/`--print`/`--bg` call. See docs/internals/ship-tail-model-free.md
# for the ruling this test encodes.
#
# This test names the ship-tail file set specifically and has no opt-in
# escape, because the invariant it protects is not billing but "this path
# never needs a model."
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$DIR/../.."

SHIP_TAIL_FILES=(
    "scripts/handover/merge-on-green.sh"
    "scripts/handover/chief-kit/ready-check.sh"
    "scripts/handover/chief-kit/tick.sh"
    "scripts/check-ci.sh"
)

PATTERN='(^|[^A-Za-z0-9_-])claude([^A-Za-z0-9_-].*)?[^A-Za-z0-9_-](-p|--print|--bg)($|[^A-Za-z0-9_-])'

pass=0
fail=0
check() {
    if [ "$1" = "$2" ]; then
        pass=$((pass + 1))
        echo "PASS: $3"
    else
        fail=$((fail + 1))
        echo "FAIL: $3 -- got '$1' want '$2'"
    fi
}

if ! tmp="$(mktemp -d -t test-ship-tail-model-free.XXXXXX)"; then
    echo "FAIL test-ship-tail-model-free -- mktemp -d failed" >&2
    exit 1
fi
trap 'rm -rf "$tmp"' EXIT

fixture="$tmp/merge-on-green.sh"
cp "$REPO/scripts/handover/merge-on-green.sh" "$fixture"
printf '\nclaude -p "drive the merge"\n' >>"$fixture"

if grep -En "$PATTERN" -- "$fixture" >/dev/null 2>&1; then
    got="matched"
else
    got="no-match"
fi
check "$got" "matched" "T1 injected headless call in fixture is caught"

fixture2="$tmp/tick.sh"
cp "$REPO/scripts/handover/chief-kit/tick.sh" "$fixture2"
printf '\nclaude \\\n  -p "drive the merge"\n' >>"$fixture2"

if joined2="$(sed -e ':a' -e 'N' -e '$!ba' -e 's/\\\n/ /g' -- "$fixture2")"; then
    # pipefail-ok: capture full grep output (no -q) instead of piping into
    match2="$(printf '%s\n' "$joined2" | grep -E "$PATTERN")"
    if [ -n "$match2" ]; then
        got2="matched"
    else
        got2="no-match"
    fi
else
    got2="sed-error"
fi
check "$got2" "matched" "T3 line-continuation-split headless call in fixture is caught"

violations=()
for f in "${SHIP_TAIL_FILES[@]}"; do
    path="$REPO/$f"
    if [ ! -f "$path" ]; then
        violations+=("$f:missing")
        continue
    fi
    grep_out="$(grep -En "$PATTERN" -- "$path" 2>&1)"
    grep_rc=$?
    if [ "$grep_rc" -eq 2 ]; then
        violations+=("$f:grep-error:$grep_out")
    elif [ "$grep_rc" -eq 0 ]; then
        while IFS=: read -r line_no _; do
            [ -z "$line_no" ] && continue
            violations+=("$f:$line_no")
        done <<<"$grep_out"
    else
        if ! joined="$(sed -e ':a' -e 'N' -e '$!ba' -e 's/\\\n/ /g' -- "$path")"; then
            violations+=("$f:sed-error")
            continue
        fi
        # pipefail-ok: same capture-not-`-q` fix as above.
        match="$(printf '%s\n' "$joined" | grep -E "$PATTERN")"
        grep_rc2=$?
        if [ "$grep_rc2" -eq 2 ]; then
            violations+=("$f:grep-error")
        elif [ -n "$match" ]; then
            violations+=("$f:line-continuation-split")
        fi
    fi
done

if [ "${#violations[@]}" -eq 0 ]; then
    got="clean"
else
    got="${violations[*]}"
fi
check "$got" "clean" "T2 ship-tail files stay model-free"

[ "$fail" -eq 0 ] && echo "PASS test-ship-tail-model-free ($pass/$((pass + fail)))"
[ "$fail" -eq 0 ] || { echo "FAIL test-ship-tail-model-free ($fail/$((pass + fail)) failed)"; exit 1; }
