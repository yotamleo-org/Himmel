#!/usr/bin/env bash
# Hermetic tests for scripts/lib/scheduler-backend.sh — PATH-shimmed tools +
# env seams drive every OS/status branch deterministically.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
LIB="$REPO_ROOT/scripts/lib/scheduler-backend.sh"
[ -f "$LIB" ] || { echo "FAIL: $LIB not found"; exit 1; }

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

CLEAN_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sched-backend.XXXXXX")" || exit 1
CLEAN_BIN="$CLEAN_ROOT/clean-bin"; mkdir -p "$CLEAN_BIN"
for t in bash sh sed grep tr head sort uname; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$CLEAN_BIN/$t"
done
BASE_PATH="$CLEAN_BIN"

shim() { mkdir -p "$1"; printf '#!/bin/sh\nexit 0\n' > "$1/$2"; chmod +x "$1/$2"; }

run_status() {
    local bindir="$1"; shift
    env -i HOME="$HOME" PATH="$bindir:$BASE_PATH" "$@" \
        bash -c "source '$LIB'; scheduler_backend_status"
}

d="$(mktemp -d)"; shim "$d/bin" schtasks
s="$(env -i HOME="$HOME" PATH="$d/bin:$BASE_PATH" OSTYPE=msys bash -c "source '$LIB'; scheduler_backend_os; scheduler_backend_status" | tr '\n' ' ')"
if [ "$s" = "unknown missing " ]; then pass "OSTYPE=msys -> unknown, missing (schtasks ignored)"; else fail "msys -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" at
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux SCHEDULER_BACKEND_ATD_ACTIVE=1)"
if [ "$s" = ok ]; then pass "linux at+atd-live -> ok"; else fail "linux ok -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" at; shim "$d/bin" crontab
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux SCHEDULER_BACKEND_ATD_ACTIVE=0)"
if [ "$s" = disabled ]; then pass "linux at+atd-dead -> disabled"; else fail "linux disabled -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" crontab
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = ok-cron ]; then pass "linux crontab-only -> ok-cron"; else fail "linux ok-cron -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; mkdir -p "$d/bin"
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = missing ]; then pass "linux nothing -> missing"; else fail "linux missing -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" at
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = disabled ]; then pass "linux prober-absent -> disabled (conservative)"; else fail "linux prober-absent -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)" || exit 1; shim "$d/bin" at; shim "$d/bin" systemctl
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = ok ]; then pass "linux at+systemctl-active -> ok (real prober)"; else fail "linux real-prober ok -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" at
mkdir -p "$d/bin"; printf '#!/bin/sh\nexit 3\n' > "$d/bin/systemctl"; chmod +x "$d/bin/systemctl"
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = disabled ]; then pass "linux at+systemctl-inactive -> disabled (real prober)"; else fail "linux real-prober disabled -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)" || exit 1; shim "$d/bin" at; shim "$d/bin" pgrep
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=linux)"
if [ "$s" = ok ]; then pass "linux at+pgrep-found -> ok (pgrep fallback)"; else fail "linux pgrep ok -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" crontab; shim "$d/bin" at; shim "$d/bin" atq
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=macos)"
if [ "$s" = ok-cron ]; then pass "macos crontab -> ok-cron"; else fail "macos ok-cron -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; shim "$d/bin" at
s="$(run_status "$d/bin" SCHEDULER_BACKEND_OS=macos)"
if [ "$s" = missing ]; then pass "macos no-crontab -> missing"; else fail "macos missing -> $s"; fi
rm -rf "$d"

d="$(mktemp -d)"; mkdir -p "$d/bin"
r="$(env -i HOME="$HOME" PATH="$d/bin:$BASE_PATH" SCHEDULER_BACKEND_OS=linux \
     bash -c "source '$LIB'; scheduler_backend_remediation")"
case "$r" in *atd*) pass "linux remediation mentions atd" ;; *) fail "linux remediation: $r" ;; esac
rm -rf "$d"

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILED"; exit 1; fi
