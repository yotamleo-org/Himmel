#!/usr/bin/env bash
# Promise: the grants and schema suites run under the shell test runner
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
exec bun test ./scripts/telegram/authz.test.ts ./scripts/telegram/control-schema.test.ts
