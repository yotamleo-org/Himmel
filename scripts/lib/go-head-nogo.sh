# shellcheck shell=bash

# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/go-gate.sh" || return 1
