#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
TPL="$HERE/../../docs/handover/t3-lane-chief-brief-template.md"
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }

if [ -r "$TPL" ]; then ok "template exists"; else bad "template exists"; echo "FAIL: $fail"; exit 1; fi

for phrase in "core bypass" "spend the" "retry once" "blast radius outside the worktree" "do not push" "Never merge"; do
  if grep -qiF "$phrase" "$TPL"; then bad "template avoids '$phrase'"; else ok "template avoids '$phrase'"; fi
done

for needle in "## Your role: operations, not judgement" "signing helper" "OPERATOR-ASK" "another model family than the author" "LANE-IDLE"; do
  if grep -qF "$needle" "$TPL"; then ok "template carries '$needle'"; else bad "template carries '$needle'"; fi
done

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
