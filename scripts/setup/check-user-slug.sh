#!/usr/bin/env bash
# USER_SLUG resolve-or-advise.
# PLATFORM GUARD: POSIX bash 3.2+.
set -uo pipefail

_dotenv_root=""
case "${1:-}" in
  --dotenv-root) _dotenv_root="${2:-}" ;;
  -h|--help)
    cat <<'USAGE'
check-user-slug.sh - print the resolved USER_SLUG, or say how to set one.

Usage: check-user-slug.sh [--dotenv-root <dir>]
  --dotenv-root <dir>  also read USER_SLUG from the settings of <dir>, as the hooks and
                       handover scripts do; the .env.example placeholder does not count
Exit codes: 0 resolved (the slug on stdout), 2 usage, 3 not resolved (setup continues),
4 the check itself could not run. The source of the slug and any advice go to stderr.
USAGE
    exit 0 ;;
  "") ;;
  *) echo "usage: check-user-slug.sh [--dotenv-root <dir>]" >&2; exit 2 ;;
esac
if [ "${1:-}" = "--dotenv-root" ] && [ -z "$_dotenv_root" ]; then
  echo "usage: check-user-slug.sh [--dotenv-root <dir>]" >&2; exit 2
fi
if [ "$#" -gt 2 ] || { [ -z "${1:-}" ] && [ "$#" -gt 0 ]; }; then
  echo "usage: check-user-slug.sh [--dotenv-root <dir>]" >&2; exit 2
fi

_here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
_user_slug_lib="$_here/../lib/user-slug.sh"
# shellcheck source=../lib/user-slug.sh
# shellcheck disable=SC1091
if ! . "$_user_slug_lib" || ! declare -F user_slug_verify >/dev/null 2>&1; then
  echo "user-slug: could not load the resolver at $_user_slug_lib — the probe itself did not run (this is NOT a resolved-or-advised outcome)" >&2
  exit 4
fi

if [ -n "$_dotenv_root" ] && [ -z "${USER_SLUG:-}" ]; then
  _load_dotenv_lib="$_here/../lib/load-dotenv.sh"
  # shellcheck source=../lib/load-dotenv.sh
  # shellcheck disable=SC1091
  if ! . "$_load_dotenv_lib" || ! declare -F load_dotenv >/dev/null 2>&1; then
    echo "user-slug: could not load $_load_dotenv_lib — the --dotenv-root probe itself did not run (this is NOT a resolved-or-advised outcome)" >&2
    exit 4
  fi
  if ! load_dotenv --root "$_dotenv_root" USER_SLUG; then
    echo "user-slug: load_dotenv failed for --root $_dotenv_root — the --dotenv-root probe itself did not run (this is NOT a resolved-or-advised outcome)" >&2
    exit 4
  fi
  if [ -n "${USER_SLUG:-}" ] && [ -f "$_dotenv_root/.env.example" ]; then
    _example_slug=$(sed -n 's/^USER_SLUG=//p' "$_dotenv_root/.env.example" | head -1)
    if [ -n "$_example_slug" ] && [ "$USER_SLUG" = "$_example_slug" ]; then
      echo "user-slug: ignoring .env's USER_SLUG — it is still .env.example's placeholder ('$_example_slug'), not a slug you chose" >&2
      USER_SLUG=""
    fi
  fi
fi

if _slug=$(user_slug_verify WARN); then
  printf '%s' "$_slug"
  exit 0
fi

cat >&2 <<'SLUG_ADVISORY'

  Setup CONTINUES — no step below this one uses USER_SLUG.
  Consequence: until you set one of the three sources above, the tooling that
  DOES use it cannot derive your paths — handover buckets
  (<state-root>/<USER_SLUG>/...), registry.json's user field, and scratch dir
  names. Each resolves the slug when it runs, so setting any source later fixes
  them all with no re-run of setup.
SLUG_ADVISORY
exit 3
