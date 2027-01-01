#!/usr/bin/env bash
# doc-freshness-advisory.sh: /pr-check's advisory on documentation drift.
# Exit: 0 for an advisory or none, 2 the anchor handoff failed.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2

case "${1:-}" in
  -h|--help)
cat <<'EOF'
Usage:
  bash scripts/cr/doc-freshness-advisory.sh

A relative call, also with --help, runs the version in the checkout HIMMEL_REPO names and
exits 2 when that is unset. An absolute path runs this file.

Stdout contract - same three shapes the fence printed, ASCII only:
  Doc-freshness (advisory) - mapped sources changed without their docs:
    - <src> -> update <doc>
  (Advisory only - does not block this PR.)
or, when the advise worker found no drift:
  Doc-freshness: no mapped-source-vs-doc drift in range.
or nothing at all, when the advise worker is inactive.

Exit: 0 for an advisory or help, 2 if the anchor handoff fails.
EOF
    exit 0 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

db=""
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if . "$HIMMEL_ROOT/scripts/guardrails/lib.sh" 2>/dev/null; then
    db="$(default_branch 2>/dev/null || true)"
fi
[ -n "$db" ] || db=main

# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
load_dotenv --root "$(_load_dotenv_primary_for "$HIMMEL_ROOT")" HIMMEL_DOC_FRESHNESS || true

DF_LIB="$HIMMEL_ROOT/scripts/lib/doc-freshness.sh"
[ -f "$DF_LIB" ] || exit 0
# shellcheck source=../lib/doc-freshness.sh
# shellcheck disable=SC1091
. "$DF_LIB" 2>/dev/null || exit 0

if df_worker_active advise; then
    drift="$(df_detect "$db...HEAD" 2>/dev/null || true)"
    if [ -n "$drift" ]; then
        echo "Doc-freshness (advisory) - mapped sources changed without their docs:"
        printf '%s\n' "$drift" | awk -F'\t' 'NF>=2{printf "  - %s -> update %s\n", $(1), $(2)}'
        echo "(Advisory only - does not block this PR.)"
    else
        echo "Doc-freshness: no mapped-source-vs-doc drift in range."
    fi
fi

exit 0
