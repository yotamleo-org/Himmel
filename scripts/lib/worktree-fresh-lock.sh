#!/usr/bin/env bash
# worktree-fresh-lock.sh — is a worktree's worker still
# holding a FRESH scripts/handover/queue-lock.sh lock on its own handover doc?
#

# shellcheck disable=SC2034  # WORKTREE_FRESH_LOCK_DETAIL is an output contract global, read by sourcing scripts
WORKTREE_FRESH_LOCK_DETAIL=""

_WFL_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_WFL_QUEUE_LOCK="$_WFL_SCRIPT_DIR/../handover/queue-lock.sh"

_wfl_resume_cwd() {
    local v
    v=$(awk '
        /^---[[:space:]]*$/ { fm++; if (fm == 2) exit; next }
        fm == 1 && /^resume_cwd:[[:space:]]*/ {
            sub(/^resume_cwd:[[:space:]]*/, "")
            print
            exit
        }
    ' "$1" 2>/dev/null)
    v="${v%"${v##*[![:space:]]}"}"
    v="${v#\'}"; v="${v%\'}"
    v="${v#\"}"; v="${v%\"}"
    printf '%s\n' "$v"
}

_wfl_find_fresh_doc() {
    local wt_norm="$1" root lockdir doc rcwd rcwd_norm out
    # shellcheck source=../handover/queue-lock.sh
    . "$_WFL_QUEUE_LOCK"
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        [ -d "$root/.locks/queue" ] || continue
        for lockdir in "$root"/.locks/queue/*.lock; do
            [ -d "$lockdir" ] || continue
            [ -f "$lockdir/owner.json" ] || continue
            doc=$(_ql_json_field "$lockdir/owner.json" handover)
            [ -n "$doc" ] || continue
            [ -f "$doc" ] || continue
            rcwd=$(_wfl_resume_cwd "$doc")
            [ -n "$rcwd" ] || continue
            rcwd_norm=$(cd "$rcwd" 2>/dev/null && pwd) || rcwd_norm="$rcwd"
            [ "$rcwd_norm" = "$wt_norm" ] || continue
            out=$(queue_lock_status "$doc" 2>/dev/null) || true
            case "$out" in
                *"status: FRESH"*)
                    printf '%s\n' "$doc"
                    return 0
                    ;;
            esac
        done
    done <<EOF
$(_ql_lock_roots)
EOF
    return 1
}

worktree_fresh_locked() {
    local wt="$1" wt_norm doc
    WORKTREE_FRESH_LOCK_DETAIL=""
    wt_norm=$(cd "$wt" 2>/dev/null && pwd) || wt_norm="$wt"
    doc=$(_wfl_find_fresh_doc "$wt_norm") || return 1
    [ -n "$doc" ] || return 1
    WORKTREE_FRESH_LOCK_DETAIL="its worker's handover doc still holds a FRESH queue lock: $doc"
    return 0
}
