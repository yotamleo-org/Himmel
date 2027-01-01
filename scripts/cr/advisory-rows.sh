#!/usr/bin/env bash
set -uo pipefail
HERE="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec bash "$HERE/../handover/advisory-rows.sh" "$@"
