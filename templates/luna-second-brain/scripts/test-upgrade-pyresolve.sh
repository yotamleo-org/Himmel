#!/usr/bin/env bash
# Hermetic test for upgrade.sh's _resolve_python. Proves the engine picks a
# working python3/python, skips broken executables and rejects other launchers.
#
# It extracts the REAL _resolve_python from upgrade.sh (no logic duplication),
# then exercises it against shimmed PATHs. bash 3.2-safe; fully hermetic (own
# temp dir + temp PATH; touches no real vault/template).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UPGRADE="$HERE/upgrade.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1 — $2"; FAILED=$((FAILED + 1)); }

FN="$(sed -n '/^_resolve_python()/,/^}/p' "$UPGRADE")"
case "$FN" in
    *"_resolve_python()"*"for c in python3 python; do"*) : ;;
    *) echo "FAIL extraction — _resolve_python not captured from $UPGRADE"; exit 1 ;;
esac
eval "$FN"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mk_stub() { printf '#!/bin/sh\nexit 49\n' > "$1"; chmod +x "$1"; }
mk_real() { printf '#!/bin/sh\necho 1\n' > "$1"; chmod +x "$1"; }
mk_noise() { printf '#!/bin/sh\necho "Python was not found"\nexit 0\n' > "$1"; chmod +x "$1"; }

P="$TMP/pos"; mkdir -p "$P"
mk_stub "$P/python3"
mk_real "$P/python"
got="$(PATH="$P:$PATH" _resolve_python || true)"
if [ "$got" = "python" ]; then
    pass "resolver skips the python3 stub and selects python"
else
    fail "resolver positive" "expected 'python', got '$got'"
fi

N="$TMP/neg"; mkdir -p "$N"
mk_stub "$N/python3"; mk_stub "$N/python"; mk_stub "$N/py"
PATH="$N:$PATH" _resolve_python >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then
    pass "resolver returns nonzero when no working python is reachable"
else
    fail "resolver negative" "expected nonzero rc, got 0"
fi

H="$TMP/happy"; mkdir -p "$H"
mk_real "$H/python3"
got="$(PATH="$H:$PATH" _resolve_python || true)"
if [ "$got" = "python3" ]; then
    pass "resolver picks a working python3 first (canonical Linux/macOS path)"
else
    fail "resolver happy path" "expected 'python3', got '$got'"
fi

Y="$TMP/pyonly"; mkdir -p "$Y"
mk_stub "$Y/python3"; mk_stub "$Y/python"; mk_real "$Y/py"
got="$(PATH="$Y:$PATH" _resolve_python)"; rc=$?
if [ "$rc" -ne 0 ] && [ -z "$got" ]; then
    pass "resolver rejects the unsupported py launcher"
else
    fail "resolver unsupported launcher" "expected nonzero rc and no interpreter, got rc=$rc '$got'"
fi

Z="$TMP/noise"; mkdir -p "$Z"
mk_noise "$Z/python3"; mk_real "$Z/python"
got="$(PATH="$Z:$PATH" _resolve_python || true)"
if [ "$got" = "python" ]; then
    pass "resolver rejects an exit-0 stub that prints non-'1' noise"
else
    fail "resolver noise-stub gate" "expected 'python', got '$got'"
fi

echo ""
if [ "$FAILED" -eq 0 ]; then echo "All _resolve_python tests passed."; else echo "$FAILED test(s) failed."; exit 1; fi
