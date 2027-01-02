#!/usr/bin/env bash
# plan-claude.sh [claude options] < prompt -- one headless call on the plan the user is signed in to.
# exit: 90 the key remover is missing, 91/92 a key is left, 93 an option that could bring one back.
set -uo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/native-auth-pin.sh" || exit 90
for arg in "$@"; do
  case "$arg" in
    --settings | --settings=* | --setting-sources | --setting-sources=* | --bare)
      echo "plan-claude: refused, $arg could bring in a key that bills by use" >&2
      exit 93 ;;
  esac
done
if native_auth_pin_guest_key; then
  echo "plan-claude: refused, this test machine runs on a key that bills by use" >&2
  exit 92
fi
native_auth_pin_env || exit 91
native_auth_scrub_env
[ -z "$(native_auth_pin_left)" ] || exit 92
exec claude -p --setting-sources "" "$@"
