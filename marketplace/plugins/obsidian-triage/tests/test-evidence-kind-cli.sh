#!/usr/bin/env bash
set -u -o pipefail
exec node "$(dirname "${BASH_SOURCE[0]}")/test-evidence-kind.mjs"
