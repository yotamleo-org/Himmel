#!/usr/bin/env bash
# test-launcher-context-env-parity.sh: the claude-codex launcher feeds the context-window env pair from CODEX_CONTEXT_WINDOW,
# never a numeric literal, and defaults the dispatch effort to xhigh (decision 223).
# bash 3.2-safe; grep + coreutils only.
# shellcheck disable=SC2016  # literal $VAR text IS the assertion — never expand
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
BASH_TWIN="$SCRIPTS/claude-codex"
LANES_JSON="$SCRIPTS/lanes/lanes.json"

fails=0
for f in "$BASH_TWIN" "$LANES_JSON"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: missing twin $f"
    fails=$((fails + 1))
  fi
done

check() {
  if grep -qE "$3" "$2" 2>/dev/null; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (no line matching /$3/ in $2)"
    fails=$((fails + 1))
  fi
}

check 'claude-codex exports CLAUDE_CODE_MAX_CONTEXT_TOKENS="$CODEX_CONTEXT_WINDOW"' \
  "$BASH_TWIN" '^export CLAUDE_CODE_MAX_CONTEXT_TOKENS="\$CODEX_CONTEXT_WINDOW"'
check 'claude-codex exports CLAUDE_CODE_AUTO_COMPACT_WINDOW="$CODEX_CONTEXT_WINDOW"' \
  "$BASH_TWIN" '^export CLAUDE_CODE_AUTO_COMPACT_WINDOW="\$CODEX_CONTEXT_WINDOW"'

check 'claude-codex defaults CLAUDE_CODE_EFFORT_LEVEL to xhigh (overridable)' \
  "$BASH_TWIN" '^export CLAUDE_CODE_EFFORT_LEVEL="\$\{CLAUDE_CODE_EFFORT_LEVEL:-xhigh\}"'
last_effort_export=$(grep -E '^export CLAUDE_CODE_EFFORT_LEVEL=' "$BASH_TWIN" | tail -n 1)
if [ "$last_effort_export" = 'export CLAUDE_CODE_EFFORT_LEVEL="${CLAUDE_CODE_EFFORT_LEVEL:-xhigh}"' ]; then
  echo "ok: the last CLAUDE_CODE_EFFORT_LEVEL export in claude-codex is the xhigh default"
else
  echo "FAIL: the last CLAUDE_CODE_EFFORT_LEVEL export in claude-codex is not the xhigh default (got: $last_effort_export)"
  fails=$((fails + 1))
fi
check 'lanes.json claudex row says the launcher defaults effort to xhigh' \
  "$LANES_JSON" 'launcher defaults effort to xhigh'
for stale in high medium; do
  if grep -qE "launcher defaults effort to $stale" "$LANES_JSON" 2>/dev/null; then
    echo "FAIL: lanes.json still says the launcher defaults effort to $stale"
    fails=$((fails + 1))
  else
    echo "ok: lanes.json no longer claims a $stale launcher default"
  fi
done

echo
if [ "$fails" -eq 0 ]; then
  echo "ALL PASS"
  exit 0
fi
echo "context-env parity FAILED"
exit 1
