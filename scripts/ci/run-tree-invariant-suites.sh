#!/usr/bin/env bash
# Platform guard (posix-bash): bash 3.2+, GNU or BSD xargs.
set -uo pipefail

list="${1:-scripts/ci/tree-invariant-suites.txt}"
[ -r "$list" ] || { echo "run-tree-invariant-suites: cannot read $list" >&2; exit 2; }
. "$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || exit 2
logs="$(tmpdir)" || exit 2
trap 'rm -rf "$logs"' EXIT
suites="$logs/suites"
grep -vE '^[[:space:]]*(#|$)' "$list" | cut -f1 > "$suites"
[ -s "$suites" ] || { echo "run-tree-invariant-suites: $list names no suite" >&2; exit 2; }
if [ -n "${TREE_SUITE_SKIP:-}" ]; then
    printf '%s\n' "$TREE_SUITE_SKIP" | tr -s '[:space:]' '\n' | grep -vxFf - "$suites" > "$suites.kept"
    mv "$suites.kept" "$suites"
    [ -s "$suites" ] || { echo "run-tree-invariant-suites: TREE_SUITE_SKIP leaves no suite" >&2; exit 2; }
fi

run_one() {
    log="$LOGS/$(printf '%s' "$1" | tr / _).log"
    case "$1" in
        *.sh) bash "$1" ;;
        *.mjs) node --test "$1" ;;
        scripts/ci-orchestrator/*.test.ts) (cd scripts/ci-orchestrator && node_modules/.bin/vitest run "${1#scripts/ci-orchestrator/}") ;;
        scripts/jira/*.test.ts) (cd scripts/jira && node_modules/.bin/vitest run "${1#scripts/jira/}") ;;
        *) echo "run-tree-invariant-suites: unknown file type, not run: $1"; false ;;
    esac > "$log" 2>&1 && return 0
    echo "FAILED $1"
    cat "$log"
    return 1
}
export -f run_one
export LOGS="$logs"
# shellcheck disable=SC2016
xargs -P "${TREE_SUITE_JOBS:-4}" -I{} bash -c 'run_one "$1"' _ {} < "$suites"
