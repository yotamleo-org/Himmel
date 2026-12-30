#!/usr/bin/env bash
# Only a scheduled job of an older install calls this: it takes the code map's jobs off this computer.
bash "$(dirname "${BASH_SOURCE[0]}")/../cleanup/retire-map-jobs.sh"
exit 0
