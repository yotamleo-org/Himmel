#!/usr/bin/env bash
# standalone-cli: chief — after the merge, to correct the stored copies
exec node "$(dirname "$0")/correct-copies.mjs" "$@"
