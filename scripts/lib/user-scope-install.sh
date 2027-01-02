#!/usr/bin/env bash
set -uo pipefail

case "${HIMMEL_USER_SCOPE_INSTALL:-}" in
    1) exit 0 ;;
    0) exit 1 ;;
esac

command -v jq >/dev/null 2>&1 || exit 0
record="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/install-profile.json"

if [ -e "$record" ]; then
    scope=$(jq -r '.scope // ""' "$record" 2>/dev/null) || exit 0
    [ "$scope" != user ] || exit 0
fi

in_use="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
for settings in "$in_use" "$HOME/.claude/settings.json"; do
    [ -e "$settings" ] || continue
    wired=$(jq -r '
        ((.env.HIMMEL_REPO // "") != "") or
        ([.hooks // {} | .. | .command? // empty
          | select(test("(block-edit-on-main|block-read-secrets|auto-approve-safe-bash|auto-arm-on-cap)\\.sh"))] | length > 0) or
        ((.statusLine.command? // "") | test("marketplace/plugins/claude-hud/dist/index[.]js|scripts/(statusline/bin/statusline|where-are-we/statusline)[.]sh"))
    ' "$settings" 2>/dev/null) || wired=unreadable
    [ "$wired:$settings" != "unreadable:$in_use" ] || exit 0
    [ "$wired" != true ] || exit 0
done
exit 1
