#!/usr/bin/env bash
# Promise: the secrets guard refuses and allows as in test-block-read-secrets.sh (the rows from the peer bridge on).
# selector: names scripts/hooks/test-block-read-secrets.sh scripts/hooks/block-read-secrets.sh cursor.json scripts/harnesses/codex.json scripts/harnesses/antigravity.json scripts/harnesses/grok.json scripts/hooks/block-bank-lift-writes.sh scripts/handover/chief-kit/append-results.sh scripts/handover/queue-lock.sh scripts/lib/load-dotenv.sh scripts/telegram/restart-bridge.sh scripts/lib/himmel-tmp.sh scripts/hooks/run-hook-with-bash.js index.js .claude/settings.json scripts/lib/api-credit-state.mjs .codex/hooks.json marketplace/plugins/himmel-ops/hooks/hooks.json scripts/harnesses/registry.jq scripts/lib/himmel-secrets
set -uo pipefail
exec bash "$(dirname "$0")/test-block-read-secrets.sh" --part c
