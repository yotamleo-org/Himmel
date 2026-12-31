#!/usr/bin/env bash
# Moved to scripts/handover/line-pass.sh; this forwarder stays until the old folder goes.
exec bash "$(dirname "${BASH_SOURCE[0]}")/../line-pass.sh" "$@"
