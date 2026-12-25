# shellcheck shell=bash

_GO_HEAD_NOGO_DIR=$(dirname "${BASH_SOURCE[0]}")
# shellcheck source=scripts/lib/go-gate.sh
# shellcheck disable=SC1091
. "$_GO_HEAD_NOGO_DIR/go-gate.sh" || return 1
