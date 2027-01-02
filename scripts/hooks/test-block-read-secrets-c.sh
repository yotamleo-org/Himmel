#!/usr/bin/env bash
# Promise: the secrets guard refuses and allows as in test-block-read-secrets.sh (the rows from the peer bridge on).
# selector: names test-block-read-secrets.sh block-read-secrets.sh cursor.json codex.json antigravity.json grok.json block-bank-lift-writes.sh append-results.sh queue-lock.sh load-dotenv.sh restart-bridge.sh himmel-tmp.sh run-hook-with-bash.js index.js settings.json api-credit-state.mjs
set -uo pipefail
exec bash "$(dirname "$0")/test-block-read-secrets.sh" --part c
