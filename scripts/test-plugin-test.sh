#!/usr/bin/env bash
# Smoke test for scripts/plugin-test.sh.
# Structural arg-handling checks + one end-to-end run that proves the helper
# self-bootstraps a plugin's deps and reaches a GREEN baseline.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/plugin-test.sh"
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

if bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "syntax"; fi

bash "$SCRIPT" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no args -> exit 2"; else bad "no args exited $rc (want 2)"; fi

bash "$SCRIPT" definitely-not-a-plugin >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "unknown plugin -> exit 2"; else bad "unknown plugin exited $rc (want 2)"; fi

bash "$SCRIPT" . >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no package.json -> exit 2"; else bad "no-package.json exited $rc (want 2)"; fi

if [ -f "$ROOT/marketplace/plugins/luna-correlate/package.json" ]; then
  out="$(bash "$SCRIPT" luna-correlate 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then ok "luna-correlate end-to-end exits 0 (green baseline)"; else bad "luna-correlate exited $rc; output tail: $(printf '%s' "$out" | tail -5)"; fi
  if grepq "$out" "0 fail"; then ok "luna-correlate test run reports 0 fail"; else bad "no '0 fail' line in output"; fi
else
  ok "luna-correlate absent — skipping end-to-end (no plugin to test)"
fi

echo ""
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed."; exit 1; fi
echo "all checks passed."
