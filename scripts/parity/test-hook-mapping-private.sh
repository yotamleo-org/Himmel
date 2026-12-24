#!/usr/bin/env bash
# Promise: before a merge from our computers, a missing or outdated private list of hook states would go unnoticed.
set -uo pipefail

if [ -n "${CI:-}" ]; then
    echo "skipped: the private list is not on a CI machine; test-hook-inventory.sh checks the public one there"
    exit 0
fi
exec bash "$(dirname "$0")/test-hook-inventory.sh" --require-mapping
