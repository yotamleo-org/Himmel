#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
exec node --test scripts/cr/coderabbit-local.test.mjs
