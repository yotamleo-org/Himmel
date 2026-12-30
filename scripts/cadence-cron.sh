#!/usr/bin/env bash
# Status ignores paused rows. Arm and disarm still need to find them.
cadence_live_entries() {
    awk -v marker="$1" '!/^[[:space:]]*#/ && index($0, marker)'
}
