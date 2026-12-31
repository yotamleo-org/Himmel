#!/usr/bin/env bash
# Promise: the shared UI glossary (scripts/lib/ui-names.json) validates and its loader and CLI resolve sample names and handle unknown keys.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
bash js-tests-end.sh -- node --test tests/ui-names.test.mjs
