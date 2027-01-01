#!/usr/bin/env bash
# Moved to scripts/handover/escape-classes.sh; this forwarder stays until the old folder goes.
HERE="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec bash "$HERE/../handover/escape-classes.sh" "$@"
