#!/usr/bin/env bash
# Moved to scripts/handover/chief-target.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../chief-target.sh" "$@"
