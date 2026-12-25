#!/usr/bin/env bash
# test-rule-files-agree.sh — the rules CLAUDE.md and AGENTS.md both carry are one text.
# Platform guard: bash 3.2+, awk, grep.
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
START='<!-- shared-rules:start -->'
END='<!-- shared-rules:end -->'

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $*"; }
bad() { fail=$((fail + 1)); echo "not ok - $*"; }

block() {
  awk -v s="$START" -v e="$END" '
    $0 == s { starts++; inside = 1; next }
    $0 == e { ends++; if (!inside) exit 3; inside = 0; next }
    inside { print }
    END { if (starts != 1 || ends != 1 || inside) exit 3 }
  ' "$1"
}

agree() {
  local claude agents
  claude=$(block "$1/CLAUDE.md") || { echo "CLAUDE.md needs one '$START' line and one '$END' line after it"; return 1; }
  agents=$(block "$1/AGENTS.md") || { echo "AGENTS.md needs one '$START' line and one '$END' line after it"; return 1; }
  [ -n "$claude" ] || { echo "the shared rules in CLAUDE.md are empty"; return 1; }
  [ "$claude" = "$agents" ] || { echo "the shared rules differ; copy the block from CLAUDE.md into AGENTS.md"; return 1; }
  grep -q 'AGENTS\.md' "$1/GEMINI.md" || { echo "GEMINI.md no longer sends the reader to AGENTS.md"; return 1; }
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/rule-files.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT

fixture() {
  printf '# c\n%s\nrule one\n%s\n' "$START" "$END" > "$tmp/CLAUDE.md"
  printf '# a\n%s\nrule one\n%s\nonly codex\n' "$START" "$END" > "$tmp/AGENTS.md"
  printf 'read AGENTS.md\n' > "$tmp/GEMINI.md"
}

refuses() {
  if agree "$tmp" >/dev/null; then bad "$1 is accepted"; else ok "$1 is refused"; fi
}

fixture
if agree "$tmp"; then ok "the same block in both files passes"; else bad "the same block in both files is refused"; fi
printf '# a\n%s\nrule two\n%s\n' "$START" "$END" > "$tmp/AGENTS.md"
refuses "a hand edit to one copy"
fixture
printf '# a\nrule one\n' > "$tmp/AGENTS.md"
refuses "a file without the markers"
fixture
printf '# c\n%s\n%s\n' "$START" "$END" > "$tmp/CLAUDE.md"
refuses "an empty block"
fixture
printf 'read nothing\n' > "$tmp/GEMINI.md"
refuses "a GEMINI.md that names no rules file"

if why=$(agree "$ROOT"); then ok "the repository's rule files agree"; else bad "the repository's rule files: $why"; fi

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
