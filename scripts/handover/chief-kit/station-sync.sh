#!/usr/bin/env bash
# Moved to scripts/handover/station-sync.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../station-sync.sh" "$@"
