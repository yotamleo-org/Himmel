#!/usr/bin/env bash
# Moved to scripts/handover/red-main.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../red-main.sh" "$@"
