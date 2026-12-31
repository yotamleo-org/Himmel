#!/usr/bin/env bash
# Moved to scripts/handover/fleet-manifest.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../fleet-manifest.sh" "$@"
