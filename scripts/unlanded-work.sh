#!/usr/bin/env bash
# unlanded-work.sh — find local branches ahead of main that never became a PR
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/resolve-node.sh
. "$SELF_DIR/lib/resolve-node.sh"
node="$(resolve_node)" || {
    echo "unlanded-work: node not found — nothing was checked" >&2
    case " $* " in *" --health "*) echo "SWEEP-ERROR (sweep) node not found — nothing was checked" ;; esac
    exit 1
}
exec "$node" "$SELF_DIR/doctor/unlanded.mjs" "$@"
