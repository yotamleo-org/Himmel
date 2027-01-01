#!/usr/bin/env bash
# run-suite.sh — Run ONE scan root of the shell-suite tree per
# call, then return.
# Platform guard: chief kit is Linux-only by design; bash 3.2-safe.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
run-suite.sh: run ONE root of the shell-test tree, so a worker can read its inbox between roots.
Usage: run-suite.sh --plan                      print the roots, run nothing
       run-suite.sh [--runner <path>] [<root>]  run that root (default: the first)
Prints "CHECKPOINT <i>/<n> <root> rc=<rc> next=<root|none>".
Exit: the root's own status; 2 this help, bad usage or unknown root.
EOF
  exit 2 ;;
esac

RUNNER=""
ROOT=""
PLAN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --plan) PLAN=1 ;;
        --runner)
            [ $# -ge 2 ] || { echo "run-suite: --runner needs a path" >&2; exit 2; }
            RUNNER="$2"; shift ;;
        -*) echo "run-suite: unknown flag: $1" >&2; exit 2 ;;
        *)
            [ -z "$ROOT" ] || { echo "run-suite: one root per call (got '$ROOT' and '$1'); the call boundary is the checkpoint" >&2; exit 2; }
            ROOT="$1" ;;
    esac
    shift
done

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
SELF="$(cd "$(dirname "$0")/../../.." && pwd)"
TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "run-suite: not in a git work tree" >&2; exit 2; }
cd "$TOP" || exit 2
QUIET_RUN="$SELF/scripts/quiet-run.sh"
[ -n "$RUNNER" ] || RUNNER="$SELF/scripts/ci/run-shell-tests.sh"

plan() {
    git ls-files -co --exclude-standard -- 'scripts/*/**' \
        | grep -E '/test-[^/]*\.sh$' \
        | awk -F/ '{print $1 "/" $2}' | sort -u
    top_files="$(git ls-files -co --exclude-standard -- 'scripts/test-*.sh')"
    if [ -n "$top_files" ]; then echo top; fi
}
PLAN_LIST="$(plan)"
N=$(printf '%s\n' "$PLAN_LIST" | grep -c .)

if [ "$PLAN" -eq 1 ]; then
    printf '%s\n' "$PLAN_LIST"
    exit 0
fi

[ "$N" -gt 0 ] || { echo "run-suite: no scan roots found" >&2; exit 2; }
[ -n "$ROOT" ] || ROOT="$(printf '%s\n' "$PLAN_LIST" | head -1)"
ROOT="${ROOT%/}"
IDX="$(printf '%s\n' "$PLAN_LIST" | grep -nxF -- "$ROOT" | head -1 | cut -d: -f1)"
[ -n "$IDX" ] || { echo "run-suite: '$ROOT' is not a scan root (see --plan)" >&2; exit 2; }
NEXT="$(printf '%s\n' "$PLAN_LIST" | sed -n "$((IDX + 1))p")"
[ -n "$NEXT" ] || NEXT=none

RC=0
if [ "$ROOT" = top ]; then
    NESTED="$(git ls-files -co --exclude-standard -- 'scripts/*test-*.sh')"
    SKIPS=()
    while IFS= read -r f; do
        case "$f" in scripts/*/*) SKIPS+=(--skip-extra "${f#scripts/}") ;; esac
    done <<EOF
$NESTED
EOF
    bash "$QUIET_RUN" suite-root -- bash "$RUNNER" scripts ${SKIPS[@]+"${SKIPS[@]}"} || RC=$?
else
    bash "$QUIET_RUN" suite-root -- bash "$RUNNER" "$ROOT" || RC=$?
fi

echo "CHECKPOINT $IDX/$N $ROOT rc=$RC next=$NEXT"
exit "$RC"
