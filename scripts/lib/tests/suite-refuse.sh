#!/usr/bin/env bash
# Promise: a suite leaves rows out only inside the closed test sandbox, never on GitHub, and always with the reason in its output.
# Platform guard: bash 3.2; sourced by test suites.

# shellcheck source=../suite-bwrap.sh
. "$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/../suite-bwrap.sh" || return 1

suite_in_sandbox() {
  [ "${GITHUB_ACTIONS:-}" != true ] && _sb_marker_ok
}

suite_lacks() {
  local _what=$1
  shift
  suite_in_sandbox || return 1
  ! "$@" >/dev/null 2>&1 || return 1
  printf 'SKIP: NO VERDICT: %s; the closed test sandbox cannot provide it, GitHub runs this in full\n' "$_what"
}
