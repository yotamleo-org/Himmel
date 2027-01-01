#!/usr/bin/env bash
# evidence: docs/configuration.md describes the shipped critic panel with no standing claude row (codex hard, CodeRabbit best-effort, a claude_floor field in place of a panel row, the API lane in the eval only), matching scripts/handover/critics.json.
# not-shown: the api-lane refused alert count itself (claude-api.sh was fixed by an earlier PR; its node --test rows run in the suite, not here)
# not-shown: the rendered docs page and the prose of the rest of docs/configuration.md
set -u

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
helper="$repo/scripts/evidence/drivers/himmel/10455.claims.sh"

if [ ! -f "$helper" ]; then
    echo "EVIDENCE-CLAIM fails: this tree has no claims check for the panel docs"
    exit 1
fi
exec bash "$helper" "$repo"
