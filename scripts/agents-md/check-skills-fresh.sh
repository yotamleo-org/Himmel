#!/usr/bin/env bash
# Pre-commit gate: .agents/skills is regenerated from its sources (himmel-dev only).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ agents-skills-fresh: cannot source guardrails/lib.sh — fail-closed" >&2; exit 2
fi
rc=0; is_himmel_dev_repo || rc=$?
[ "$rc" -eq 2 ] && { echo "→ agents-skills-fresh: cannot resolve repo root — fail-closed" >&2; exit 2; }
[ "$rc" -eq 1 ] && { echo "→ agents-skills-fresh: skipped (not a himmel-dev checkout)" >&2; exit 0; }

staged=$(git diff --cached --no-renames --name-only -z | tr '\0' '\n') || exit 2
inputs=$(printf '%s\n' "$staged" | grep -E '^(\.claude/(commands|skills)/|marketplace/plugins/[^/]+/skills/|plugins/[^/]+/skills/|\.agents/|scripts/agents-md/|docs/internals/harness-compat\.md$|scripts/t3/test-antigravity-design-manifest\.sh$)' || true)
[ -n "$inputs" ] || exit 0

exec node scripts/agents-md/skills.mjs --check --index
