#!/usr/bin/env bash
# land-failed.sh: one alert when the landing job fails, silent until a run succeeds again.
# Exit: 0 alerted or already marked, 1 the alert program or the marker failed.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
data="${XDG_DATA_HOME:-$HOME/.local/share}"
land="${LUNA_LAND_DIR:-$data/himmel-luna-land}"
alert="${LUNA_LAND_ALERT_CMD:-$here/../../../../scripts/luna/vault-stall-chief.sh}"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

[ ! -e "$land/failed" ] || exit 0
"$alert" "luna-land $now: the landing job failed, see its journal" || exit 1
mkdir -p "$land" || exit 1
: >"$land/failed" || exit 1
