#!/usr/bin/env bash
# Lints every commit message of a range with the project's commit message gate.
# Exit: 0 all clean, 1 violations, 2 the range cannot be resolved.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-commit-range.sh: run the commit message gate over every commit of <base>..HEAD, merges left out.
Usage: check-commit-range.sh [--merge-ref] [<base-ref-or-sha>]
--merge-ref: when HEAD is a merge commit, the base is HEAD^1.
Base otherwise: the argument, else $COMMIT_RANGE_BASE, else the merge base with origin/main or master.
Exit: 0 all clean, 1 at least one violation, 2 the range cannot be resolved.
EOF
  exit 2 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_MSG="$SCRIPT_DIR/../hooks/check-commit-msg.sh"
[ -f "$CHECK_MSG" ] || { echo "ERR commit-range: $CHECK_MSG not found" >&2; exit 2; }

default_branch() {
  local b
  for b in main master; do
    if git rev-parse --verify --quiet "origin/$b" >/dev/null 2>&1; then echo "$b"; return; fi
  done
  echo main
}

MERGE_REF=0
if [ "${1:-}" = "--merge-ref" ]; then MERGE_REF=1; shift; fi

BASE="${1:-${COMMIT_RANGE_BASE:-}}"
if [ "$MERGE_REF" -eq 1 ] && git rev-parse --verify --quiet 'HEAD^2' >/dev/null 2>&1; then
  BASE="$(git rev-parse 'HEAD^1')"
fi
if [ -z "$BASE" ]; then
  db="$(default_branch)"
  BASE="$(git merge-base "origin/$db" HEAD 2>/dev/null || true)"
  [ -z "$BASE" ] && BASE="origin/$db"
fi

if ! git rev-parse --verify --quiet "$BASE" >/dev/null 2>&1; then
  echo "ERR commit-range: cannot resolve base ref '$BASE'" >&2
  exit 2
fi

if ! commits="$(git rev-list --no-merges "$BASE..HEAD" 2>/dev/null)"; then
  echo "ERR commit-range: cannot walk range $BASE..HEAD (unresolvable base?)" >&2
  exit 2
fi
if [ -z "$commits" ]; then
  echo "commit-range: no commits in $BASE..HEAD — nothing to lint"
  exit 0
fi

# shellcheck source=scripts/lib/ticket-id-internal.sh
. "$SCRIPT_DIR/../lib/ticket-id-internal.sh"
ticket_args=()
if ticket_id_author_is_external "${TICKET_ID_TRUSTED_AUTHOR:-}"; then
  ticket_args=(--ticket-optional)
fi

fails=0
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
for sha in $commits; do
  subject="$(git log -1 --format='%s' "$sha")"
  author="$(git log -1 --format='%an' "$sha")"
  git log -1 --format='%B' "$sha" > "$tmp"
  if ! TICKET_ID_AUTHOR="$author" TICKET_ID_TRUSTED_AUTHOR="${TICKET_ID_TRUSTED_AUTHOR:-}" \
      bash "$CHECK_MSG" ${ticket_args[@]+"${ticket_args[@]}"} "$tmp" >/dev/null 2>&1; then
    echo "FAIL ${sha} commit-message gate: ${subject}"
    fails=$((fails + 1))
  fi
done

if [ "$fails" -gt 0 ]; then
  echo "commit-range: ${fails} commit(s) failed the gate (base=${BASE})" >&2
  exit 1
fi
echo "commit-range: all commits clean (${BASE}..HEAD)"
exit 0
