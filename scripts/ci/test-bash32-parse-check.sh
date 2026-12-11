#!/usr/bin/env bash
# Promise: the macOS parse check names every file the stock bash 3.2 cannot parse and fails, and passes a clean tree.
# Usage: bash scripts/ci/test-bash32-parse-check.sh
set -u

CHECK="$(cd "$(dirname "$0")" && pwd)/bash32-parse-check.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/h12693.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

printf '#!/bin/bash\necho ok\n' > "$tmp/good.sh"
printf '#!/bin/bash\nif then\n' > "$tmp/broken.sh"
kw=case
# shellcheck disable=SC2016
printf '#!/bin/bash\nx=$(%s a in a) echo;; esac)\n' "$kw" > "$tmp/case-in-subst.sh"

bash "$CHECK" "$tmp/good.sh" > "$tmp/out" 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'checked=1 bad=0' "$tmp/out"; then pass "parseable file -> exit 0"; else fail "parseable file -> rc=$rc"; fi

bash "$CHECK" "$tmp/good.sh" "$tmp/broken.sh" > "$tmp/out" 2>&1; rc=$?
if [ "$rc" -eq 1 ] && grep -q "BAD $tmp/broken.sh" "$tmp/out" && grep -q 'checked=2 bad=1' "$tmp/out"; then
  pass "RED control: broken file -> exit 1, named"
else
  fail "RED control: broken file -> rc=$rc"
fi

if grep -q "BAD $tmp/good.sh" "$tmp/out"; then fail "good file wrongly named"; else pass "good file not named"; fi

bash "$CHECK" "$tmp/missing.sh" > "$tmp/out" 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "nothing to check -> exit 2"; else fail "nothing to check -> rc=$rc"; fi

BASH_BIN="$tmp/no-such-bash" bash "$CHECK" "$tmp/good.sh" > "$tmp/out" 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "missing interpreter -> exit 2"; else fail "missing interpreter -> rc=$rc"; fi

if [ "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')" = 3 ]; then
  bash "$CHECK" "$tmp/case-in-subst.sh" > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" -eq 1 ] && grep -q "BAD $tmp/case-in-subst.sh" "$tmp/out"; then
    pass "RED control: case in a command substitution fails under /bin/bash 3.2"
  else
    fail "RED control: case in a command substitution under /bin/bash 3.2 -> rc=$rc"
  fi
else
  printf '  SKIP  command-substitution case control: /bin/bash is not 3.x here\n'
fi

printf 'failures=%s\n' "$failures"
[ "$failures" -eq 0 ]
