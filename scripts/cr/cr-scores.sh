#!/usr/bin/env bash
# Usage: cr-scores.sh [--since ISO] [--until ISO] [--json] [--gating] [--window N] [--artifact kind] [--perspective on|off] [--suggestion-touch] | --by-branch [<branch>]; runs scripts/handover/cr-scores.sh.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec "$BASH" "$here/../handover/cr-scores.sh" "$@"
