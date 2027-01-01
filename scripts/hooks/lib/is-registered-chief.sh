#!/usr/bin/env bash
# is-registered-chief.sh <session-id>: exit 0 when the calling session is the registered chief's T3 session, 1 otherwise or when it cannot tell.
# A process of its own, started by block-whole-disk-search.sh after a hit, so that the guard itself reads none of these files. Bash 3.2-safe.
set -uo pipefail

HERE=${BASH_SOURCE[0]%/*}
{ [ -r "${BASH_SOURCE[0]%/*}/../../lib/go-gate.sh" ] && . "${BASH_SOURCE[0]%/*}/../../lib/go-gate.sh"; } 2>/dev/null || exit 1
{ [ -r "${BASH_SOURCE[0]%/*}/../t3-maintainer-lib.sh" ] && . "${BASH_SOURCE[0]%/*}/../t3-maintainer-lib.sh"; } 2>/dev/null || exit 1
declare -F chief_nearest_ok >/dev/null 2>&1 && declare -F t3m_caller_is_chief >/dev/null 2>&1 || exit 1
t3m_caller_is_chief "$(chief_nearest_ok)" "${1:-}" "$HERE/../../.." || exit 1
