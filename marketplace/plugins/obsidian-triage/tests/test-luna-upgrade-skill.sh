#!/usr/bin/env bash
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SKILL="$PLUGIN_DIR/skills/luna-upgrade/SKILL.md"

pass=0
fail=0

assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1))
    fi
}

echo "The commit step's staged-changes guard passes only retired .ps1 removals"
# shellcheck disable=SC2016  # the pattern matches the literal $VAULT in the skill
guard=$(grep -E '^(  && )?git -C "\$VAULT" diff --cached' "$SKILL" | sed -e 's/[[:space:]]*\\$//' | tr '\n' ' ')
tmp=$(mktemp -d "${TMPDIR:-/tmp}/luna-skill.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
v_git() { git -C "$tmp" -c user.email=t@t -c user.name=t "$@"; }
guard_verdict() { if VAULT="$tmp" bash -c "$guard"; then echo passes; else echo stops; fi; }
mkdir -p "$tmp/scripts" && echo old > "$tmp/scripts/setup.ps1" && v_git init -q && v_git add -A && v_git commit -qm seed || exit 1
v_git rm -q scripts/setup.ps1 || exit 1
assert "a staged .ps1 removal passes" "passes" "$(guard_verdict)"
mkdir -p "$tmp/scripts" && echo mine > "$tmp/scripts/mine.ps1" && v_git add scripts/mine.ps1 || exit 1
assert "a user's own staged .ps1 stops" "stops" "$(guard_verdict)"
v_git rm -q --cached scripts/mine.ps1 && echo note > "$tmp/note.md" && v_git add note.md || exit 1
assert "any other staged file stops" "stops" "$(guard_verdict)"
v_git add scripts/mine.ps1 && v_git commit -qm mine && v_git rm -q scripts/mine.ps1 || exit 1
assert "a user's own staged .ps1 removal stops" "stops" "$(guard_verdict)"

echo ""
echo "Results: $pass passed, $fail failed"
if [ "$fail" -gt 0 ]; then exit 1; fi
