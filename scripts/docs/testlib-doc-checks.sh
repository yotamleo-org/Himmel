# shellcheck shell=bash
# Promise: each documentation check gets a fresh repository and the suite removes them all on exit.
# shellcheck source=scripts/lib/fixture-tempdir.sh
. "$HERE/../lib/fixture-tempdir.sh" || exit 1

FIXTURE_ROOT=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$FIXTURE_ROOT"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

expect() {
  if [ "$RC" -eq "$1" ]; then
    ok
  else
    bad "$2: expected rc=$1, got rc=$RC"
    printf '%s\n' "$OUT" | sed 's/^/    /' >&2
  fi
}

expect_says() {
  case "$OUT" in
    *"$1"*) ok ;;
    *)
      bad "$2: output does not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
  esac
}

expect_silent_about() {
  case "$OUT" in
    *"$1"*)
      bad "$2: output should not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
    *) ok ;;
  esac
}
