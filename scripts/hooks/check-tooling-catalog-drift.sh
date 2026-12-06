#!/usr/bin/env bash
# scripts/hooks/check-tooling-catalog-drift.sh
#
# Pre-commit hook: runs the catalog freshness check only when the staged change
# touches an input of gen-tooling-catalog.sh. It reads the staged name list
# itself because pre-commit's files: filter never passes a deleted path, so a
# deleted catalog input would otherwise skip the check. The header-scraped
# scripts come from the generator's own SCRIPTS list, so the two cannot drift.
# Any failure to read the index or the list runs the check rather than skip it.
# git-env-ok: pre-commit exports GIT_INDEX_FILE, and the staged index is what this reads
set -uo pipefail

GEN=scripts/docs/gen-tooling-catalog.sh
FIXED_INPUTS='^(marketplace/|\.claude/settings\.json$|docs/tooling-catalog\.md$|scripts/docs/gen-tooling-catalog\.sh$|scripts/lanes/plugin-profiles\.json$|scripts/plugin-upstreams\.json$|scripts/handover/chief-kit/platform-dropped\.re$)'

staged=$(git -c core.quotePath=false diff --cached --name-only --no-renames) || exec bash "$GEN" --check
listed=$(sed -n '/^SCRIPTS = \[/,/^\]/p' "$GEN" | grep -o '"scripts/[^"]*"' | tr -d '"')
[ -n "$listed" ] || exec bash "$GEN" --check

if ! grep -Eq "$FIXED_INPUTS" <<<"$staged" && ! grep -Fxqf <(printf '%s\n' "$listed") <<<"$staged"; then
    exit 0
fi
exec bash "$GEN" --check
