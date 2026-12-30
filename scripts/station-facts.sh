#!/usr/bin/env bash
# Copy policy/fixtures/station.example.json to ~/.himmel/station.json and
# replace the example with checked, non-sensitive observations before installing.
set -uo pipefail
case "$*" in
    --install|--remove) exec bash "$(dirname "$0")/lib/station-facts-block.sh" "$1" ;;
    *) echo "Usage: bash scripts/station-facts.sh --install|--remove" >&2; exit 2 ;;
esac
