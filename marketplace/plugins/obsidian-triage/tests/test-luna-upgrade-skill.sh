#!/usr/bin/env bash
# Invariant tests for the obsidian-triage:luna-upgrade skill and its slash-command
# wrapper.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_DIR="$(cd "$PLUGIN_DIR/../../.." && pwd)"

SKILL="$PLUGIN_DIR/skills/luna-upgrade/SKILL.md"
COMMANDS_DIR="$REPO_DIR/.claude/commands"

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

echo "Test 1: SKILL.md exists at canonical path"
[ -r "$SKILL" ] && exists=yes || exists=no
assert "$SKILL exists" "yes" "$exists"
if [ "$exists" = "no" ]; then
    echo "Results: $pass passed, $fail failed"; exit 1
fi

echo "Test 2: SKILL.md frontmatter has required fields"
fm_lines=$(awk '/^---$/{c++; next} c==1' "$SKILL")
if grep -qE "^name:[[:space:]]+luna-upgrade[[:space:]]*$" <<<"$fm_lines"; then name_ok=yes; else name_ok=no; fi
assert "frontmatter name: luna-upgrade" "yes" "$name_ok"
if grep -qE "^description:[[:space:]]+\S" <<<"$fm_lines"; then desc_ok=yes; else desc_ok=no; fi
assert "frontmatter description: present + non-empty" "yes" "$desc_ok"

echo "Test 3: name matches skill directory (loader convention)"
skill_dir_name="$(basename "$(dirname "$SKILL")")"
assert "skill dir = luna-upgrade" "luna-upgrade" "$skill_dir_name"

echo "Test 4: description starts with 'Use when' (CSO best practice)"
if grep -qE "^description:[[:space:]]+Use when" <<<"$fm_lines"; then cso_ok=yes; else cso_ok=no; fi
assert "description starts with 'Use when'" "yes" "$cso_ok"

echo "Test 5: no project command wraps the skill (it answers to /luna-upgrade itself)"
grep -lE 'skill:[[:space:]]*"obsidian-triage:luna-upgrade"' "$COMMANDS_DIR"/*.md >/dev/null
case $? in 0) wrapped=yes ;; 1) wrapped=no ;; *) wrapped=scan-error ;; esac
assert "no .claude/commands file dispatches obsidian-triage:luna-upgrade" "no" "$wrapped"

echo "Test 7: skill body documents the upgrade contract (engine + dry-run -> confirm -> apply + --vault-dir)"
for marker in "upgrade.sh" "--dry-run" "--vault-dir" "--yes" "--check"; do
    if grep -qF -e "$marker" "$SKILL"; then present=yes; else present=no; fi
    assert "skill body references: $marker" "yes" "$present"
done
if grep -qiE "confirm" "$SKILL"; then confirm_ok=yes; else confirm_ok=no; fi
assert "skill body documents a confirm step" "yes" "$confirm_ok"

echo "Test 8: the commit step's staged-changes guard passes only retired .ps1 removals"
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
