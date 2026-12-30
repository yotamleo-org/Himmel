#!/usr/bin/env bash
# Invariant tests for the _evidence/ scan guard.
#
# Structural: verify -not -path '*/_evidence/*' IS present in
# harvest/triage/archive runbooks and ABSENT from synthesize-clips.md.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CMDS="$PLUGIN_DIR/commands"

pass=0
fail=0
assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

echo "Test 1: -not -path '*/_evidence/*' in harvest-clips.md"
if grep -qF -- "-not -path '*/_evidence/*'" "$CMDS/harvest-clips.md"; then f=yes; else f=no; fi
assert "harvest-clips.md has _evidence/ scan guard" "yes" "$f"

echo "Test 2: -not -path '*/_evidence/*' in triage-clips.md"
if grep -qF -- "-not -path '*/_evidence/*'" "$PLUGIN_DIR/references/triage-clips/scan-unprocessed.md" && grep -qF "references/triage-clips/scan-unprocessed.md" "$CMDS/triage-clips.md"; then f=yes; else f=no; fi
assert "triage-clips.md has _evidence/ scan guard" "yes" "$f"

echo "Test 3: -not -path '*/_evidence/*' in archive-clips.md"
if grep -qF -- "-not -path '*/_evidence/*'" "$CMDS/archive-clips.md"; then f=yes; else f=no; fi
assert "archive-clips.md has _evidence/ scan guard" "yes" "$f"

echo "Test 4: -not -path '*/_evidence/*' ABSENT from synthesize-clips.md (synthesize sees _evidence/)"
if grep -qF -- "-not -path '*/_evidence/*'" "$CMDS/synthesize-clips.md"; then f=present; else f=absent; fi
assert "synthesize-clips.md does NOT have _evidence/ guard (correct)" "absent" "$f"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -gt 0 ] && exit 1 || exit 0
