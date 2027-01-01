#!/usr/bin/env bash
# Moved to scripts/handover/red-main.sh; this forwarder stays until the old folder goes.
dir=$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
exec bash "$dir/red-main.sh" "$@"
