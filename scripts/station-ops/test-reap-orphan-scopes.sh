#!/usr/bin/env bash
# Promise: the orphan reaper stops only himmel-batch-suite scopes whose launcher and parent are both gone, and leaves every live or unproven scope running.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REAPER="$REPO_ROOT/scripts/station-ops/reap-orphan-scopes.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
SCRATCH="$(himmel_tmp_mkdir test-reap-orphan-scopes)" || { echo "FAIL: himmel_tmp_mkdir"; exit 1; }
trap 'rm -rf "$SCRATCH"' EXIT

CASES=0
FAILED=0
pass() { CASES=$((CASES + 1)); echo "PASS $1"; }
fail() { CASES=$((CASES + 1)); FAILED=$((FAILED + 1)); echo "FAIL $1"; }

STUB="$SCRATCH/systemctl"
# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >> "$STUB_CALLS"' \
  '[ "$1" = --user ] || { echo "stub: expected --user, got $1" >&2; exit 64; }' \
  'case "$2" in list-units) cat "$STUB_UNITS" ;; stop) [ -n "${3:-}" ] || exit 64 ;; *) echo "stub: unexpected subcommand $2" >&2; exit 64 ;; esac' \
  'exit 0' > "$STUB"
chmod +x "$STUB"

N=0
setup() {
  N=$((N + 1))
  W="$SCRATCH/w$N"
  mkdir -p "$W/state/cgroup-scopes" "$W/proc"
  : > "$W/calls"
  : > "$W/units"
}

unit_row() { printf '%s loaded active running %s\n' "$1" "$1" >> "$W/units"; }
meta() { printf 'launcher_pid=%s\nparent_pid=%s\n' "$2" "$3" > "$W/state/cgroup-scopes/$1.meta"; }
live() { mkdir -p "$W/proc/$1"; }

run_reaper() {
  env STUB_CALLS="$W/calls" STUB_UNITS="$W/units" REAP_SCOPES_SYSTEMCTL="$STUB" \
    REAP_SCOPES_STATE_DIR="$W/state" REAP_SCOPES_PROC_DIR="$W/proc" bash "$REAPER" "$@" 2>&1
}

stops() { grep -c ' stop ' "$W/calls" || true; }

S1=himmel-batch-suite-4001-1700000000.scope
S2=himmel-batch-suite-4002-1700000001.scope

setup
unit_row "$S1"
meta "$S1" 4001 4000
out=$(run_reaper)
if [ "$(stops)" = 1 ] && grep -q "stop $S1" "$W/calls" && [ ! -e "$W/state/cgroup-scopes/$S1.meta" ] \
  && grep -q "stopped $S1" <<< "$out" && grep -q orphan-scope-reaped "$W/state/cgroup-scopes/reaped.jsonl"; then
  pass "orphan scope with dead launcher and parent is stopped, meta removed, row logged"
else
  fail "orphan scope reap: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
meta "$S1" 4001 4000
live 4001
out=$(run_reaper)
if [ "$(stops)" = 0 ] && [ -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "negative control: live launcher keeps the scope"
else
  fail "live launcher scope was touched: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
meta "$S1" 4001 4000
live 4000
out=$(run_reaper)
if [ "$(stops)" = 0 ] && [ -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "negative control: live parent keeps the scope"
else
  fail "live parent scope was touched: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
unit_row "$S2"
meta "$S1" 4001 4000
meta "$S2" 4002 4000
live 4002
out=$(run_reaper)
if [ "$(stops)" = 1 ] && grep -q "stop $S1" "$W/calls" && ! grep -q "stop $S2" "$W/calls"; then
  pass "only the orphan of two scopes is stopped"
else
  fail "mixed scopes: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
out=$(run_reaper)
if [ "$(stops)" = 0 ]; then
  pass "negative control: no meta and dead scope pid is left running"
else
  fail "no-meta dead pid was reaped: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
printf 'launcher_pid=4001\n' > "$W/state/cgroup-scopes/$S1.meta"
out=$(run_reaper)
if [ "$(stops)" = 0 ]; then
  pass "negative control: meta without parent_pid is left running"
else
  fail "meta without parent_pid was reaped: stops=$(stops) out=$out"
fi

setup
unit_row "$S1"
live 4001
out=$(run_reaper)
if [ "$(stops)" = 0 ]; then
  pass "no meta and live scope pid is kept"
else
  fail "no-meta live pid was reaped: out=$out"
fi

setup
unit_row "$S1"
meta "$S1" 4001 4000
out=$(run_reaper --dry-run)
if [ "$(stops)" = 0 ] && grep -q "would stop $S1" <<< "$out" && [ -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "--dry-run lists the orphan and stops nothing"
else
  fail "--dry-run: stops=$(stops) out=$out"
fi

setup
meta "$S1" 4001 4000
out=$(run_reaper)
if [ ! -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "stale meta of an inactive scope is cleaned"
else
  fail "stale meta kept: out=$out"
fi

setup
meta "$S1" 4001 4000
live 4000
out=$(run_reaper)
if [ -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "negative control: stale meta with a live parent is kept"
else
  fail "stale meta with live parent deleted: out=$out"
fi

setup
meta "$S1" 4001 4000
live 4001
out=$(run_reaper)
if [ -e "$W/state/cgroup-scopes/$S1.meta" ]; then
  pass "negative control: stale meta with a live launcher is kept"
else
  fail "stale meta with live launcher deleted: out=$out"
fi

setup
if [ "$(uname -s)" = Linux ]; then
  echo "SKIP non-systemd fallback (macOS only)"
else
  out=$(env -u REAP_SCOPES_SYSTEMCTL REAP_SCOPES_STATE_DIR="$W/state" bash "$REAPER" 2>&1)
  rc=$?
  if [ "$rc" = 0 ] && [ -z "$out" ] && [ ! -s "$W/calls" ]; then
    pass "macOS without systemctl exits 0 cleanly and calls nothing"
  else
    fail "macOS no-op: rc=$rc out=$out"
  fi
fi

if [ "$FAILED" -eq 0 ]; then
  echo "OK: all $CASES cases passed"
  exit 0
fi
echo "FAILED: $FAILED of $CASES cases failed"
exit 1
