#!/usr/bin/env bash
# Usage: known-findings.sh --diff [<range>] | --prompt | --list | --classify | --ladder | --refresh; runs scripts/handover/known-findings.sh.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" || exit 1
exec "$BASH" "$here/../handover/known-findings.sh" "$@"
