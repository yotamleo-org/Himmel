#!/usr/bin/env bash
# scripts/t3/impl-family-sweep.sh - stamp the author model of every unsettled T3 thread's worktree branch.
#
# Usage: impl-family-sweep.sh        (no arguments; the chief runs it when chief-duty-sweep.sh prints `DUTY unstamped`)
# Reads scripts/t3/thread-list.sh (with the process walk, which is what gives each unsettled thread its worktreePath).
# For each unsettled thread with a worktreePath it runs
#   set-impl-family.sh --model <thread model> --source t3:<threadId> --actor sweep --worktree <path>
# which appends a lineage row to that worktree's own repository ledger (once per model change, never twice for the same one).
# A thread whose newest lineage row for source t3:<threadId> has actor `chief` is left alone: that is the chief's override.
# Prints one line per thread it could not stamp, and nothing otherwise:
#   UNSTAMPABLE <threadId> <model>     exit 10: the model maps to no family (an `unknown` row was appended, which holds the branch)
#   STALE-WORKTREE <threadId> <path>   exit 12: the path is gone or is not a usable repository
#   STAMP-FAILED <threadId> <code>     any other failure (13: the lineage ledger could not be read or the appended row did not verify,
#                                      14: no readable signing key); nothing is appended when the ledger could not be read
# Exit 11 (a detached or default-branch worktree) prints nothing and appends nothing.
# rc 0 the pass ran; rc 2 the thread list could not be read.
# Env seams: those of thread-list.sh (T3_SEND_BIN, T3_SEND_PROJECT, T3_USERDATA, T3_PROC).
# Platform: bash 3.2+, jq, node.
set -u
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
