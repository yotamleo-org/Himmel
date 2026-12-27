#!/usr/bin/env bash
# Suite for scripts/hooks/remarks-hook.sh: it hands the session's input to
# `remarks.py hook` in isolated mode, shows what that prints and always ends 0.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/remarks-hook-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

mkdir -p "$TMP/scripts/hooks" "$TMP/scripts/handover/chief-kit"
cp "$HOOKS/remarks-hook.sh" "$TMP/scripts/hooks/" || exit 1
kit="$TMP/scripts/handover/chief-kit/remarks.py"
start() { printf '%s' '{"session_id":"s1"}' | bash "$TMP/scripts/hooks/remarks-hook.sh" 2>&1; }

out="$(start)"; rc=$?
case "$rc $out" in "0 remarks-hook: cannot read "*) ok "a remarks.py that cannot be read is named and the start ends 0" ;; *) bad "without remarks.py: rc=$rc out=$out" ;; esac

cat > "$kit" <<'PY'
import sys
print(sys.argv[1], sys.flags.isolated, sys.stdin.read())
sys.exit(3)
PY
out="$(start)"; rc=$?
if [ "$out" = 'hook 1 {"session_id":"s1"}' ]; then ok "the input reaches remarks.py hook in isolated mode and its print comes back"; else bad "unexpected print: $out"; fi
if [ "$rc" = 0 ]; then ok "a failing remarks.py still ends 0"; else bad "rc=$rc"; fi

echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
