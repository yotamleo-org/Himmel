#!/usr/bin/env bash
d="$(cd -P -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)" || exit 2
exec bash "$d/station-sync.sh" "$@"
