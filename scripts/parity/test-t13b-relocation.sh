#!/usr/bin/env bash
# Control for T13(b) of test-ws5-invariants.sh: a marker line moved elsewhere in the diff is not counted as added.
# Platform guard: any POSIX bash 3.2+.
# Usage: bash scripts/parity/test-t13b-relocation.sh; exit 0 if all cases pass, 1 otherwise.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/t13b-reloc.XXXXXX")" || { echo "FAIL: mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

L1='const t = setInterval(tick, 1000);'
L2='const u = setInterval(other, 2000);'

run_case() {
    local name="$1" expect="$2" base_a="$3" base_b="$4" head_a="$5" head_b="$6"
    local dir="$TMP_ROOT/$name"
    mkdir -p "$dir/scripts/parity" "$dir/scripts/lib" "$dir/docs/internals" "$dir/src"
    cp "$REPO/scripts/parity/test-ws5-invariants.sh" "$REPO/scripts/parity/t12-no-bloat-lib.sh" "$dir/scripts/parity/"
    printf '| copilot | deferred |\n' > "$dir/docs/internals/lane-parity.md"
    printf '# fixture\n' > "$dir/CLAUDE.md"
    # shellcheck disable=SC2059
    printf "$base_a" > "$dir/src/a.ts"
    # shellcheck disable=SC2059
    printf "$base_b" > "$dir/src/b.ts"
    local g=(git -C "$dir" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null)
    "${g[@]}" init -q -b main >/dev/null 2>&1 || { fail "$name: fixture git init failed"; return; }
    "${g[@]}" add -A >/dev/null 2>&1
    "${g[@]}" commit -q -m base >/dev/null 2>&1 || { fail "$name: fixture base commit failed"; return; }
    "${g[@]}" checkout -q -b feat >/dev/null 2>&1
    # shellcheck disable=SC2059
    printf "$head_a" > "$dir/src/a.ts"
    # shellcheck disable=SC2059
    printf "$head_b" > "$dir/src/b.ts"
    "${g[@]}" add -A >/dev/null 2>&1
    "${g[@]}" commit -q -m feat >/dev/null 2>&1 || { fail "$name: fixture feat commit failed"; return; }

    local out rc
    out="$(bash "$dir/scripts/parity/test-ws5-invariants.sh" --base main 2>&1)"; rc=$?
    local ok=0
    if [ "$expect" = "PASS" ]; then
        case "$out" in *"PASS T13 no-always-on"*) [ "$rc" -eq 0 ] && ok=1 ;; esac
    else
        case "$out" in *"FAIL T13(b)"*) [ "$rc" -eq 1 ] && ok=1 ;; esac
    fi
    if [ "$ok" -eq 1 ]; then
        pass "$name -> $expect (rc=$rc)"
    else
        fail "$name -> expected $expect, got rc=$rc: $(printf '%s' "$out" | grep -E 'T13|FAIL' | tr '\n' '|')"
    fi
}

echo "== T13(b): relocated marker lines are neutral =="
run_case move PASS \
    "export const x = 1;\n$L1\n" "export const y = 2;\n" \
    "export const x = 1;\n" "export const y = 2;\n$L1\n"
run_case move-reindented PASS \
    "export const x = 1;\n$L1\n" "export const y = 2;\n" \
    "export const x = 1;\n" "export const y = 2;\n    $L1  \n"

echo "== T13(b): genuinely new marker code still FAILS =="
run_case brand-new FAIL \
    "export const x = 1;\n" "export const y = 2;\n" \
    "export const x = 1;\n" "export const y = 2;\n$L1\n"
run_case different-line FAIL \
    "export const x = 1;\n$L1\n" "export const y = 2;\n" \
    "export const x = 1;\n" "export const y = 2;\n$L2\n"
run_case move-and-duplicate FAIL \
    "export const x = 1;\n$L1\n" "export const y = 2;\n" \
    "export const x = 1;\n" "export const y = 2;\n$L1\n$L1\n"

if [ "$failures" -ne 0 ]; then
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
echo "PASS: T13(b) relocation control (5 cases)"
exit 0
