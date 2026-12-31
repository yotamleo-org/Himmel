#!/usr/bin/env bash
# Promise: a doubly owned or resurrected optional tool id is never accepted.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
command -v node >/dev/null 2>&1 || { echo "test-optional-tools: node is required" >&2; exit 1; }

node "$here/optional-tools-lint.mjs" --auto-base || exit 1
[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || bash "$here/../lib/js-tests-end.sh" -- node --test "$here/test-optional-tools.test.mjs"
