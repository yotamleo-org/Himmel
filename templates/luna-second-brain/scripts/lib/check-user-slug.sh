#!/usr/bin/env bash
# check-user-slug.sh — USER_SLUG resolve-or-advise, the template twin of himmel's scripts/setup/check-user-slug.sh. Usage: bash scripts/lib/check-user-slug.sh
# resolved → stdout = bare slug, stderr = its source, rc=0; unresolved → stderr WARN + consequence, rc=3; usage error → rc=2.
# Advisory, not fatal: no step after setup.sh [2/6] reads USER_SLUG, and this twin's user-slug.sh has only env var + git config.
set -uo pipefail

if [ "$#" -gt 0 ]; then
  echo "usage: check-user-slug.sh" >&2
  exit 2
fi

_here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=user-slug.sh
# shellcheck disable=SC1091
. "$_here/user-slug.sh"

if _slug=$(user_slug_verify WARN); then
  printf '%s' "$_slug"
  exit 0
fi

cat >&2 <<'SLUG_ADVISORY'

  Setup CONTINUES — no step below this one uses USER_SLUG.
  Consequence: until you set USER_SLUG (env or .env) or a git identity,
  tooling that derives per-operator paths (handover buckets, scratch dir
  names) cannot resolve yours. Setting either one later needs no re-run of setup.
SLUG_ADVISORY
exit 3
