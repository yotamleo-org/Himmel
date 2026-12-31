#!/usr/bin/env bash
# Promise: the three-database storage foundation (scripts/lib/sqlite-store.mjs and the staged schemas) passes its suite under Node and Bun.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
scratch="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp/sqlite-store-tests}"
mkdir -p "$scratch" || exit 1
root="$(mktemp -d "$scratch/sqlite-store-suite.XXXXXX")" || exit 1 # prim-ok: isolated SQLite fixture root
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/tmp" || exit 1
export TMPDIR="$root/tmp" SQLITE_TMPDIR="$root/tmp"
rc=0
bash js-tests-end.sh -- node --test tests/sqlite-store.test.mjs || rc=1
if command -v bun >/dev/null 2>&1; then
  bash js-tests-end.sh -- bun test ./tests/sqlite-store.test.mjs || rc=1
fi
exit "$rc"
