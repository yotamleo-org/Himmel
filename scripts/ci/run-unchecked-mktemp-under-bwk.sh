#!/usr/bin/env bash
# shellcheck disable=SC2016  # the awk program below is single-quoted on
# purpose -- it must not be expanded by this shell.
set -euo pipefail

BWK_COMMIT="5739fd79bcfc75ba7526773d0cf634521f8aca3c"
BWK_REPO="https://github.com/onetrueawk/awk.git"

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || { echo "run-unchecked-mktemp-under-bwk: cannot load scripts/lib/prim.sh" >&2; exit 1; }
build_dir="$(tmpdir)" || exit 1
trap 'rm -rf "$build_dir" "${shim_dir:-}"' EXIT
git clone --quiet "$BWK_REPO" "$build_dir"
git -C "$build_dir" checkout --quiet "$BWK_COMMIT"
make -C "$build_dir" >/dev/null

shim_dir="$(tmpdir)" || exit 1
ln -s "$build_dir/a.out" "$shim_dir/awk"

if ! echo x | "$shim_dir/awk" '{ print }' >/dev/null 2>&1; then
  echo "run-unchecked-mktemp-under-bwk: built awk failed on a trivial well-formed program at $BWK_COMMIT -- build is broken, not a real one-true-awk build" >&2
  exit 1
fi

if echo x | "$shim_dir/awk" '{ if ($0 ~ /^[^A-Za-z0-9_./-]/) print }' >/dev/null 2>&1; then
  echo "run-unchecked-mktemp-under-bwk: built awk did not reproduce the BWK bracket-class parse error at $BWK_COMMIT -- not a real one-true-awk build" >&2
  exit 1
fi

PATH="$shim_dir:$PATH" bash scripts/lib/test-unchecked-mktemp.sh
