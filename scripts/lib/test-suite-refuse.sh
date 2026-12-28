#!/usr/bin/env bash
# Promise: outside the closed test sandbox, on GitHub, or with its need met, no suite can leave a row out through suite-refuse.sh.
# Platform guard: bash 3.2, no network, scratch files only.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "${TMPDIR:-.}/suite-refuse-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
unset GITHUB_ACTIONS
# shellcheck source=tests/suite-refuse.sh
. "$HERE/tests/suite-refuse.sh" || { echo "FAIL: cannot load suite-refuse.sh"; exit 1; }

fails=0
eq() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$3]!=[$2]"; fails=$((fails + 1)); fi; }

MARKER="$W/marker"
_sb_marker_path() { printf '%s' "$MARKER"; }
lacks() { rc=0; out="$(suite_lacks "$@")" || rc=$?; }

lacks "the parser" false
eq "no marker: the row runs" "1:" "$rc:$out"

printf '%s\n' "$SUITE_SANDBOX_MARKER" >"$MARKER"
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: root can write every file, so no marker counts as read-only here"
else
  lacks "the parser" false
  eq "a writable marker is not the sandbox: the row runs" "1:" "$rc:$out"

  chmod 444 "$MARKER"
  lacks "the parser" false
  eq "sandbox, need missing: the row is left out" "0" "$rc"
  eq "sandbox, need missing: one line starts with SKIP and names the need" "1" "$(grep -c '^SKIP: NO VERDICT: the parser; ' <<<"$out")"

  lacks "the parser" true
  eq "sandbox, need met: the row runs" "1:" "$rc:$out"

  rc=0
  out="$(GITHUB_ACTIONS=true suite_lacks "the parser" false)" || rc=$?
  eq "GitHub, even with a marker: the row runs" "1:" "$rc:$out"

  chmod 644 "$MARKER"
  printf 'something else\n' >"$MARKER"
  chmod 444 "$MARKER"
  lacks "the parser" false
  eq "a marker with other text is not the sandbox: the row runs" "1:" "$rc:$out"
fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
