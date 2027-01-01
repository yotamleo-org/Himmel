#!/usr/bin/env bash
# Moved to scripts/handover/cr-trigger-ledger.sh; this forwarder stays until the old folder goes.
dir=$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
exec bash "$dir/handover/cr-trigger-ledger.sh" "$@"
