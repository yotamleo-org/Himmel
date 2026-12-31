#!/usr/bin/env bash
# Moved to scripts/handover/drain-owe-spool.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../drain-owe-spool.sh" "$@"
