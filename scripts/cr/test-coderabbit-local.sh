#!/usr/bin/env bash
# Runs scripts/cr/coderabbit-local.test.mjs; the CodeRabbit CLI is stubbed, no live call.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
exec node --test scripts/cr/coderabbit-local.test.mjs
