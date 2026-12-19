#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
exec bun test ./scripts/telegram/authz.test.ts ./scripts/telegram/control-schema.test.ts
