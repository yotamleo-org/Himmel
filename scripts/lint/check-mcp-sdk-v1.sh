#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# check-mcp-sdk-v1.sh — refuse the v1 package `@modelcontextprotocol/sdk`.
# Exit: 0 clean, 1 findings, 2 cannot evaluate.

set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'EOF'
check-mcp-sdk-v1.sh - refuses the v1 package @modelcontextprotocol/sdk in the
tracked manifests, lockfiles and JavaScript or TypeScript imports of a checkout.

Usage: check-mcp-sdk-v1.sh [repo-root]   (default: this checkout)

A bundle under .obsidian/plugins/ is judged only on whether it embeds the v1
package. An import in a commented-out line counts too: delete the line.
Exit: 0 clean (NOTE lines may print); 1 findings (path:line:match);
      2 cannot evaluate.
EOF
        exit 0 ;;
esac

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
ROOT="${1:-$(cd "$SELF_DIR/../.." && pwd)}"

git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1 || { echo "check-mcp-sdk-v1: '$ROOT' is not a git checkout" >&2; exit 2; }

found=0
V1='@modelcontextprotocol/sdk'
VENDOR_X=(':!*/.obsidian/plugins/*' ':!.obsidian/plugins/*')

scan() {
    local label="$1"; shift
    local out rc=0
    out="$(git -C "$ROOT" grep -nIoE "$@")" || rc=$?
    case "$rc" in
        0) found=1; printf '%s\n' "$out" | sed "s|\$| [$label]|" ;;
        1) ;;
        *) echo "check-mcp-sdk-v1: git grep failed (rc=$rc)" >&2; exit 2 ;;
    esac
}

scan "v1 dependency" "\"$V1\"[[:space:]]*:" -- '*package.json' "${VENDOR_X[@]}"
scan "v1 lock entry" "$V1" -- '*package-lock.json' '*npm-shrinkwrap.json' '*bun.lock' '*yarn.lock' '*pnpm-lock.yaml' "${VENDOR_X[@]}"
scan "v1 import" "(from|import|require)[[:space:]]*[(]?[[:space:]]*['\"]${V1}['\"/]" \
    -- '*.ts' '*.tsx' '*.js' '*.jsx' '*.mjs' '*.cjs' '*.mts' '*.cts' "${VENDOR_X[@]}"
scan "v1 import" "^[[:space:]]*['\"]${V1}(/[^'\"]*)?['\"][[:space:]]*[,);]*[[:space:]]*(//.*|/[*].*)?$" \
    -- '*.ts' '*.tsx' '*.js' '*.jsx' '*.mjs' '*.cjs' '*.mts' '*.cts' "${VENDOR_X[@]}"
scan "vendored bundle embeds v1 SDK" "node_modules/${V1}[/@]" -- '*/.obsidian/plugins/*' '.obsidian/plugins/*'

notes="$(git -C "$ROOT" grep -lIE 'node_modules/@modelcontextprotocol/(server|core|node|client)[/@]' -- '*/.obsidian/plugins/*' '.obsidian/plugins/*' 2>/dev/null)"
if [ -n "$notes" ]; then
    printf '%s\n' "$notes" | while IFS= read -r f; do
        echo "NOTE vendored bundle $f embeds the split v2 packages; exact SDK version unknown (not verified by this gate)"
    done
fi
echo "NOTE externally configured MCP servers (npx, hosted, .mcp.json) are not scanned; their SDK version is unknown, see docs/internals/mcp-servers.md"

[ "$found" -eq 0 ]
