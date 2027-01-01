#!/usr/bin/env bash
# test-config-hook-rows.sh: section 3.2 of docs/configuration.md says which session checks are switched off.
# Promise: the page calls no check running that nothing starts, and no check off that a list starts.
# Platform guard: bash 3.2+, awk, grep, jq.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
PAGE="$ROOT/docs/configuration.md"
ADAPTER="$ROOT/scripts/hooks/antigravity-hook-adapter.sh"
INSTALLER="$ROOT/scripts/lib/wire-pretooluse-hooks.sh"
OFF="nothing today"
INSTALLED="runs only where the installer added it"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok - $*"; }
bad() { fail=$((fail + 1)); echo "not ok - $*"; }

WIRED=$(
  for list in .claude/settings.json .codex/hooks.json .agents/hooks.json \
    marketplace/plugins/himmel-ops/hooks/hooks.json marketplace/plugins/himmel-guard/hooks/hooks.json; do
    jq -r '.. | objects | .command // empty' "$ROOT/$list" || exit 1
  done
  grep -v '^[[:space:]]*#' "$ADAPTER"
) || { echo "a hook list could not be read" >&2; exit 1; }
ADDED=$(grep '"script":' "$INSTALLER") || { echo "the installer's hook list could not be read" >&2; exit 1; }

hook_rows() {
  awk -F'|' '
    /^### 3\.2 / { on = 1; next }
    /^### / { on = 0 }
    on && index($0, "| \140") == 1 {
      n = split($2, part, "\140")
      for (i = 2; i <= n; i += 2) if (index(part[i], "/") == 0) print part[i] "\t" $0
    }
  ' "$1"
}

in_list() { grep -qE "(^|[^A-Za-z0-9_-])$1[.](sh|js|mjs)" <<< "$2"; }

wrong_rows() {
  local name row
  while IFS=$'\t' read -r name row; do
    if in_list "$name" "$WIRED"; then
      case "$row" in *"$OFF"*) echo "$name" ;; esac
      continue
    fi
    if in_list "$name" "$ADDED"; then
      case "$row" in *"$INSTALLED"*) ;; *) echo "$name" ;; esac
    else
      case "$row" in *"$OFF"*) ;; *) echo "$name" ;; esac
    fi
  done < <(hook_rows "$1")
}

rows=$(hook_rows "$PAGE" | grep -c .)
if [ "$rows" -gt 0 ]; then ok "section 3.2 names $rows checks"; else bad "section 3.2 names no check"; fi

wrong=$(wrong_rows "$PAGE")
if [ -z "$wrong" ]; then
  ok "every check in section 3.2 is started by a hook list, or its row says where it runs or that it is off"
else
  bad "$(grep -c . <<< "$wrong") rows say something else than the hook lists:"
  printf '%s\n' "$wrong"
fi

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
TMP=$(tmpdir) || exit 1
trap 'rm -rf "$TMP"' EXIT

control() {
  printf '### 3.2 Control\n\n| \140%s\140 | %s | off | not needed |\n' "$2" "$3" > "$TMP/page.md"
  if [ "$(wrong_rows "$TMP/page.md")" = "$4" ]; then ok "control: $1"; else bad "control: $1"; fi
}
control "a made-up check in no list is found" made-up-check "every edit" made-up-check
control "the same row passes once it says the check is off" made-up-check "$OFF" ""
control "a check in a hook list passes" block-read-secrets "every read" ""
control "a check in a hook list must not be called off" block-read-secrets "$OFF" block-read-secrets
control "a check only the installer adds must say so" block-edit-on-main "every edit" block-edit-on-main

echo "# pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
