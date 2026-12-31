#!/usr/bin/env bash
# Hermetic test for scripts/lib/register-auto-arm-hook.sh.
set -uo pipefail
REPO_ROOT="$(git rev-parse --show-toplevel)"
REG="$REPO_ROOT/scripts/lib/register-auto-arm-hook.sh"
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"
[ -f "$REG" ] || { echo "FAIL: $REG not found"; exit 1; }
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

HOOK='bash "/abs/himmel/scripts/hooks/auto-arm-on-cap.sh"'

t="$(fixture_mktemp_dir)" || exit 1; s="$t/settings.json"; echo '{}' > "$s"
bash "$REG" "$s" "$HOOK" --assume-yes >/dev/null 2>&1
n="$(jq '[.hooks.PreToolUse[]?.hooks[]?.command | select(test("auto-arm-on-cap"))] | length' "$s")"
if [ "$n" -eq 1 ]; then pass "registers hook into {}"; else fail "expected 1 entry, got $n"; fi

bash "$REG" "$s" "$HOOK" --assume-yes >/dev/null 2>&1
n="$(jq '[.hooks.PreToolUse[]?.hooks[]?.command | select(test("auto-arm-on-cap"))] | length' "$s")"
if [ "$n" -eq 1 ]; then pass "idempotent (still one entry)"; else fail "2nd run -> $n entries"; fi

t2="$(fixture_mktemp_dir)" || exit 1; s2="$t2/settings.json"
echo '{"hooks":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command","command":"bash other.sh"}]}]}}' > "$s2"
bash "$REG" "$s2" "$HOOK" --assume-yes >/dev/null 2>&1
if jq -e '.hooks.PreToolUse | map(.hooks[].command) | any(test("other.sh"))' "$s2" >/dev/null; then pass "preserves existing hook"; else fail "clobbered existing hook"; fi
n="$(jq '[.hooks.PreToolUse[]?.hooks[]?.command | select(test("auto-arm-on-cap"))] | length' "$s2")"
if [ "$n" -eq 1 ]; then pass "adds exactly one auto-arm entry"; else fail "expected 1 auto-arm entry, got $n"; fi

bash "$REG" "$t/nope.json" "$HOOK" --assume-yes >/dev/null 2>&1
if [ "$?" -eq 1 ]; then pass "missing settings -> rc1"; else fail "missing settings did not rc1"; fi

t3="$(fixture_mktemp_dir)" || exit 1; s3="$t3/settings.json"; echo '{}' > "$s3"; chmod 640 "$s3"
printf 'keep' > "$t3/victim"; ln -s "$t3/victim" "$s3.tmp"
bash "$REG" "$s3" "$HOOK" --assume-yes >/dev/null 2>&1
if [ "$(cat "$t3/victim")" = "keep" ] && [ ! -L "$s3" ] && jq -e '.hooks.PreToolUse | length == 1' "$s3" >/dev/null \
    && [ "$(stat -c %a "$s3" 2>/dev/null || stat -f %Lp "$s3")" = "640" ]; then
    pass "written in one step with the file's own mode"
else
    fail "not written in one step, or the mode was lost"
fi

rm -rf "$t" "$t2" "$t3"
echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILED"; exit 1; fi
