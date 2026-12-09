#!/usr/bin/env bash
# test-guard-brief-framing-docs.sh — Promise: the guard-ticket block of the worker brief template opens with the
# two-line defensive-test framing, so a guard worker reads that its rows test our own guard and build no bypass.
# Docs-only read, no network, no live state. PLATFORM GUARD: Bash 3.2, grep only.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BRIEF="${BRIEF:-$HERE/../../docs/handover/worker-brief-template.md}"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }

block="$(grep -A 3 -F 'Guard escape tests (guard/hook tickets only; drop otherwise):' "$BRIEF")"
case "$block" in *'Defensive tests only:'*'denies a class of escape'*'builds, runs or improves a bypass'*) pass 'guard escape tests block opens with the defensive-test framing' ;; *) fail 'guard escape tests block lacks the defensive-test framing in its first lines' ;; esac

[ "$fails" -eq 0 ] || { printf '%s failed\n' "$fails"; exit 1; }
printf 'all guard brief framing rows passed\n'
