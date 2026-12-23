#!/usr/bin/env bash
# test-adopt-plugins-e2e-floor.sh - pins the floor ids adopt-plugins-e2e.sh expects to what an external core adopt enables.
# Platform guard (linux-only): a bash test harness; no VM or network.
# Usage: bash scripts/vm/test-adopt-plugins-e2e-floor.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
E2E="$REPO_ROOT/scripts/vm/adopt-plugins-e2e.sh"
TEMPLATE="$REPO_ROOT/docs/setup/settings-template.json"
INSTALL="$REPO_ROOT/scripts/machine-setup/install-plugins.sh"
FAILED=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: got '$2' want '$3'"; FAILED=$((FAILED + 1)); fi; }

command -v jq >/dev/null 2>&1 || { echo "FAIL jq missing"; exit 1; }

e2e_jq=$(sed -n "s/^  FLOOR_IDS_JQ='\(.*\)'\$/\1/p" "$E2E")
[ -n "$e2e_jq" ] || { echo "FAIL no FLOOR_IDS_JQ in $E2E"; exit 1; }
got=$(jq -c "$e2e_jq" "$TEMPLATE")

inst_jq=$(sed -n "s/^  EXPANDED=\$(jq '\(.*\)' <<< \"\$EXPANDED\").*/\1/p" "$INSTALL")
[ -n "$inst_jq" ] || { echo "FAIL cannot extract the starter filter from install-plugins.sh"; exit 1; }
want=$(jq -c "$inst_jq | [.enabledPlugins | to_entries[] | select(.value == true) | .key]" "$TEMPLATE")

check "e2e floor ids equal the install-plugins starter set" "$got" "$want"
check "starter set is non-empty" "$([ "$got" != "[]" ] && echo yes)" yes
check "every starter id is an enabled floor id" \
  "$(jq -c '. as $t | [$t.starterPlugins[] | select($t.enabledPlugins[.] == true)] | length == ($t.starterPlugins | length)' "$TEMPLATE")" true
check "e2e no longer asserts the full floor" \
  "$(grep -c "select(.value == true) | .key\]' \"\$clone" "$E2E")" 0

echo "adopt-plugins-e2e floor: $FAILED failed"
[ "$FAILED" -eq 0 ]
