#!/usr/bin/env bash
# test-cmdpos-clean.sh — lib-cmdpos-clean.sh's shared definitions are guard-pr-check-literal.sh's
# command-position predicate byte for byte. guard-pr-check-literal.sh stays
# self-contained, so its copy is the canonical one: every function or variable
# assignment the block defines must equal the same-named definition there, in
# the same order. A drift in either file fails here.
#
# Usage: bash scripts/hooks/test-cmdpos-clean.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HELPER="$HERE/lib-cmdpos-clean.sh"
GUARD="$HERE/guard-pr-check-literal.sh"
FAILED=0

pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

defs() {
    sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)(\(\) \{|=).*/\1/p' "$1"
}

names() {
    local n gd
    gd=$'\n'$(defs "$GUARD")$'\n'
    defs "$HELPER" | while IFS= read -r n; do
        case "$gd" in *$'\n'"$n"$'\n'*) echo "$n" ;; esac
    done
}

code_only() {
    grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$'
}

extract() {
    local f=$1 n
    shift
    for n in "$@"; do
        awk -v n="$n" '
            !on && index($0, n "() {") == 1 { on = 1; print; if ($0 ~ /; }$/) on = 0; next }
            !on && index($0, n "=") == 1 { print; if (gsub(/\047/, "\047") % 2 == 1) aon = 1; next }
            aon { print; if (gsub(/\047/, "\047") % 2 == 1) aon = 0; next }
            on { print; if ($0 == "}") on = 0 }
        ' "$f"
    done
}

in_sync() {
    local list
    list=$(names)
    [ -n "$list" ] || return 1
    # shellcheck disable=SC2086 # one name per word
    [ "$(extract "$HELPER" $list | code_only; echo x)" = "$(extract "$1" $list | code_only; echo x)" ]
}

if [ -n "$(names)" ]; then
    pass "helper shares definitions with the guard"
else
    fail "helper shares no definition with the guard"
fi

if names | grep -x cmdpos_clean >/dev/null; then
    pass "block defines cmdpos_clean"
else
    fail "block does not define cmdpos_clean"
fi

if in_sync "$GUARD"; then
    pass "block is byte-identical to guard-pr-check-literal.sh's definitions"
else
    fail "block drifted from guard-pr-check-literal.sh's definitions"
fi

tmp=$(mktemp "${TMPDIR:-/tmp}/cmdpos-guard.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT
awk '/^cmdpos_clean\(\) \{/ {on = 1} on && !done && /return 1/ {sub(/return 1/, "return 0"); done = 1} {print}' "$GUARD" >"$tmp"
if cmp -s "$GUARD" "$tmp"; then
    fail "control: the mutation did not change the guard copy"
elif in_sync "$tmp"; then
    fail "control: a changed cmdpos_clean byte is not reported as drift"
else
    pass "control: a changed cmdpos_clean byte is reported as drift"
fi

if [ "$FAILED" -eq 0 ]; then
    echo "OK test-cmdpos-clean: all cases passed"
    exit 0
fi
echo "ERR test-cmdpos-clean: $FAILED case(s) failed" >&2
exit 1
