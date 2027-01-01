#!/usr/bin/env bash
# scripts/t3/impl-family-sweep.sh - stamp the author model of every unsettled T3 thread's worktree branch.
# Platform: bash 3.2+, jq, node.
# Exit: 0 the pass ran, 2 usage, a missing tool or an unreadable thread list.
set -u
case "${1:-}" in
-h|--help)
  cat <<'EOF'
impl-family-sweep.sh: record the author model for every unsettled T3 thread's worktree branch.
Usage: impl-family-sweep.sh   (no arguments)
A thread whose newest record was set by the chief is left alone. Prints only threads it could not stamp:
UNSTAMPABLE <thread> <model>, STALE-WORKTREE <thread> <path>, STAMP-FAILED <thread> <code>.
Exit: 0 the pass ran, 2 the thread list could not be read or a tool is missing.
EOF
  exit 0 ;;
esac
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
MODULE="$HERE/../lib/model-family.cjs"
WRITER="$HERE/../handover/set-impl-family.sh"
[ "$#" -eq 0 ] || { echo "impl-family-sweep: takes no arguments" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "impl-family-sweep: jq is required" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "impl-family-sweep: node is required" >&2; exit 2; }

LIST="$(bash "$HERE/thread-list.sh")" || { echo "impl-family-sweep: the thread list could not be read" >&2; exit 2; }
ROWS="$(printf '%s' "$LIST" | jq -r '.threads[] | select(.state != "settled" and (.worktreePath | type == "string") and .worktreePath != "") | [.threadId, (.model // "unknown"), .worktreePath] | @tsv')" \
    || { echo "impl-family-sweep: the thread list is not the expected JSON" >&2; exit 2; }

while IFS="$(printf '\t')" read -r id model wt; do
    [ -n "$id" ] || continue
    gd="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || gd=""
    branch="$(git -C "$wt" symbolic-ref --quiet --short HEAD 2>/dev/null)" || branch=""
    if [ -n "$gd" ] && [ -n "$branch" ]; then
        if ! state="$(CR_LEDGER="$gd/cr-critic-scores.jsonl" node "$MODULE" source-state "$branch" 2>/dev/null </dev/null)" \
            || ! owner="$(printf '%s' "$state" | jq -r --arg s "t3:$id" '.[$s].actor // ""' 2>/dev/null)"; then
            echo "STAMP-FAILED $id 13"
            continue
        fi
        [ "$owner" != chief ] || continue
    fi
    rc=0
    bash "$WRITER" --model "$model" --source "t3:$id" --actor sweep --worktree "$wt" >/dev/null </dev/null || rc=$?
    case "$rc" in
        0|11) ;;
        10) echo "UNSTAMPABLE $id $model" ;;
        12) echo "STALE-WORKTREE $id $wt" ;;
        *) echo "STAMP-FAILED $id $rc" ;;
    esac
done <<EOF
$ROWS
EOF
exit 0
