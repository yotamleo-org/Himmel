#!/usr/bin/env bash
# Moved to scripts/handover/ci-fail-record.sh; this forwarder stays until the old folder goes.
dir=$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 1
exec bash "$dir/handover/ci-fail-record.sh" "$@"
